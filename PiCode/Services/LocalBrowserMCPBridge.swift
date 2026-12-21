//
//  LocalBrowserMCPBridge.swift
//  PiCode
//
//  Session-scoped loopback-only (`127.0.0.1`) Streamable HTTP MCP server backed
//  by Apple's native `Network.framework` (`NWListener`). Authenticates every
//  request with a single-session 256-bit Bearer Token and dispatches browser
//  tool calls through `BrowserMCPToolExecutor`.
//

import Foundation
import Network
import Synchronization

enum LocalBrowserMCPBridgeError: LocalizedError, Sendable {
    case listenerFailed(String)
    case portUnavailable

    var errorDescription: String? {
        switch self {
        case .listenerFailed(let detail):
            return L10n.string("Could not start local browser MCP bridge: \(detail)")
        case .portUnavailable:
            return L10n.string("Local browser MCP bridge did not receive an ephemeral loopback port.")
        }
    }
}

final class LocalBrowserMCPBridge: Sendable {
    private struct State {
        var listener: NWListener?
        var descriptor: BrowserMCPServerDescriptor?
        var activeConnections: [ObjectIdentifier: NWConnection] = [:]
        var isStopped = false
    }

    private let executor: any BrowserMCPToolExecutor
    private let queue = DispatchQueue(label: "dev.picode.browser-mcp-bridge", qos: .userInitiated)
    private let state = Mutex<State>(State())

    init(executor: any BrowserMCPToolExecutor) {
        self.executor = executor
    }

    deinit {
        stop()
    }

    var descriptor: BrowserMCPServerDescriptor? {
        state.withLock { $0.descriptor }
    }

    /// Starts an ephemeral loopback-only (`127.0.0.1:0`) HTTP listener and
    /// returns the authenticated server descriptor for `PI_EPHEMERAL_MCP_SERVERS`.
    func start() async throws -> BrowserMCPServerDescriptor {
        if let existing = state.withLock({ $0.descriptor }) {
            return existing
        }

        let token = BrowserMCPServerDescriptor.generateBearerToken()
        let sessionID = "pie-browser-\(UUID().uuidString.lowercased())"

        let tcpOptions = NWProtocolTCP.Options()
        tcpOptions.enableKeepalive = false
        let parameters = NWParameters(tls: nil, tcp: tcpOptions)
        parameters.allowLocalEndpointReuse = true
        // Bind strictly to IPv4 loopback (`127.0.0.1`), never exposed on LAN.
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host.ipv4(.loopback),
            port: .any
        )

        let listener: NWListener
        do {
            listener = try NWListener(using: parameters)
        } catch {
            throw LocalBrowserMCPBridgeError.listenerFailed(error.localizedDescription)
        }

        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let settled = Mutex<Bool>(false)

            listener.stateUpdateHandler = { [weak self] newState in
                switch newState {
                case .ready:
                    let shouldResume = settled.withLock { done -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    guard shouldResume else { return }
                    if let assignedPort = listener.port?.rawValue, assignedPort > 0 {
                        continuation.resume(returning: assignedPort)
                    } else {
                        listener.cancel()
                        continuation.resume(throwing: LocalBrowserMCPBridgeError.portUnavailable)
                    }
                case .failed(let error):
                    let shouldResume = settled.withLock { done -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    self?.stop()
                    if shouldResume {
                        continuation.resume(throwing: LocalBrowserMCPBridgeError.listenerFailed(error.localizedDescription))
                    }
                case .cancelled:
                    let shouldResume = settled.withLock { done -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    if shouldResume {
                        continuation.resume(throwing: LocalBrowserMCPBridgeError.listenerFailed("Cancelled"))
                    }
                default:
                    break
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection: connection, expectedToken: token, mcpSessionID: sessionID)
            }

            let cancelledBeforeStart = state.withLock { current -> Bool in
                if current.isStopped { return true }
                current.listener = listener
                return false
            }
            if cancelledBeforeStart {
                let shouldResume = settled.withLock { done -> Bool in
                    guard !done else { return false }
                    done = true
                    return true
                }
                listener.cancel()
                if shouldResume {
                    continuation.resume(throwing: LocalBrowserMCPBridgeError.listenerFailed("Stopped before start"))
                }
                return
            }

            listener.start(queue: queue)
        }

        let desc = BrowserMCPServerDescriptor(
            port: port,
            bearerToken: token,
            mcpSessionID: sessionID
        )
        let wasStopped = state.withLock { current -> Bool in
            if current.isStopped {
                return true
            }
            current.descriptor = desc
            return false
        }
        if wasStopped {
            listener.cancel()
            throw LocalBrowserMCPBridgeError.listenerFailed("Stopped during startup")
        }
        return desc
    }

    func stop() {
        let (listener, connections) = state.withLock { current -> (NWListener?, [NWConnection]) in
            current.isStopped = true
            let l = current.listener
            current.listener = nil
            current.descriptor = nil
            let conns = Array(current.activeConnections.values)
            current.activeConnections.removeAll()
            return (l, conns)
        }
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        for connection in connections {
            connection.cancel()
        }
    }

    // MARK: - Connection lifecycle

    private func accept(
        connection: NWConnection,
        expectedToken: String,
        mcpSessionID: String
    ) {
        let connID = ObjectIdentifier(connection)
        let shouldProceed = state.withLock { current -> Bool in
            guard !current.isStopped else { return false }
            current.activeConnections[connID] = connection
            return true
        }
        guard shouldProceed else {
            connection.cancel()
            return
        }

        connection.stateUpdateHandler = { [weak self] connState in
            switch connState {
            case .failed, .cancelled:
                self?.removeConnection(connID)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveLoop(
            connection: connection,
            connID: connID,
            accumulated: Data(),
            expectedToken: expectedToken,
            mcpSessionID: mcpSessionID
        )
    }

    private func receiveLoop(
        connection: NWConnection,
        connID: ObjectIdentifier,
        accumulated: Data,
        expectedToken: String,
        mcpSessionID: String
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            if error != nil {
                self.close(connection: connection, connID: connID)
                return
            }

            var buffer = accumulated
            if let data, !data.isEmpty {
                buffer.append(data)
            }

            switch BrowserMCPHTTPParser.parse(buffer) {
            case .incomplete:
                if isComplete || buffer.count > BrowserMCPHTTPParser.maxHeaderBytes + BrowserMCPHTTPParser.maxBodyBytes {
                    self.send(
                        response: .empty(statusCode: 400, reasonPhrase: "Bad Request"),
                        on: connection,
                        connID: connID
                    )
                } else {
                    self.receiveLoop(
                        connection: connection,
                        connID: connID,
                        accumulated: buffer,
                        expectedToken: expectedToken,
                        mcpSessionID: mcpSessionID
                    )
                }

            case .malformed:
                self.send(
                    response: .empty(statusCode: 400, reasonPhrase: "Bad Request"),
                    on: connection,
                    connID: connID
                )

            case .payloadTooLarge:
                self.send(
                    response: .empty(statusCode: 413, reasonPhrase: "Payload Too Large"),
                    on: connection,
                    connID: connID
                )

            case .parsed(let request):
                let executor = self.executor
                Task { [weak self] in
                    let response = await BrowserMCPProtocol.handleHTTPRequest(
                        request,
                        expectedToken: expectedToken,
                        mcpSessionID: mcpSessionID,
                        executor: executor
                    )
                    self?.send(response: response, on: connection, connID: connID)
                }
            }
        }
    }

    private func send(
        response: BrowserMCPHTTPResponse,
        on connection: NWConnection,
        connID: ObjectIdentifier
    ) {
        let wire = response.serialize()
        connection.send(content: wire, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.close(connection: connection, connID: connID)
        })
    }

    private func close(connection: NWConnection, connID: ObjectIdentifier) {
        removeConnection(connID)
        connection.cancel()
    }

    private func removeConnection(_ connID: ObjectIdentifier) {
        state.withLock { _ = $0.activeConnections.removeValue(forKey: connID) }
    }
}
