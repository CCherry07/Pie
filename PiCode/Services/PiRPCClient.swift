//
//  PiRPCClient.swift
//  PiCode
//
//  Typed request/response + event client over one `pi --mode rpc` process.
//
//  Responsibilities:
//   - correlate command responses by request id,
//   - route unsolicited events independently of responses,
//   - keep stderr out of the protocol path,
//   - redact nothing but never log full payloads unless the user asks.
//

import Foundation
import PieCore

enum PiRPCError: LocalizedError, Equatable {
    case notRunning
    case encodingFailed(String)
    case timeout(command: String)
    case processExited(code: Int32)
    case commandFailed(command: String, message: String)

    var errorDescription: String? {
        switch self {
        case .notRunning:
            return L10n.string("The Pi process is not running.")
        case .encodingFailed(let detail):
            return L10n.string("Could not encode the RPC command: \(detail)")
        case .timeout(let command):
            return L10n.string("Pi did not answer `\(command)` in time.")
        case .processExited(let code):
            return L10n.string("Pi exited with status \(code).")
        case .commandFailed(let command, let message):
            return L10n.string("`\(command)` failed: \(message)")
        }
    }
}

final class PiRPCClient: AgentRuntime, @unchecked Sendable {
    /// Default timeout for commands that should answer promptly. Long-running
    /// commands (bash, compact, export) opt out with `timeout: .infinity`.
    static let defaultTimeout: TimeInterval = 60

    /// The harness this client is running (Pi by default). Set by the factory.
    var descriptor: HarnessDescriptor = .descriptor(for: .pi)

    private let process: PiProcess
    private let lock = NSLock()
    private var pending: [String: CheckedContinuation<RPCResponse, Error>] = [:]
    private var timeouts: [String: DispatchWorkItem] = [:]
    private var isStopped = false
    private var requestCounter = 0

    /// Raw RPC records, for the diagnostics log. Never enabled by default.
    private var _recordsPayloads = false
    var recordsPayloads: Bool {
        get { lock.withLock { _recordsPayloads } }
        set { lock.withLock { _recordsPayloads = newValue } }
    }

    private var _onEvent: ((PiEvent, JSONValue) -> Void)?
    var onEvent: ((PiEvent, JSONValue) -> Void)? {
        get { lock.withLock { _onEvent } }
        set { lock.withLock { _onEvent = newValue } }
    }

    private var _onResponseWithoutID: ((RPCResponse) -> Void)?
    var onResponseWithoutID: ((RPCResponse) -> Void)? {
        get { lock.withLock { _onResponseWithoutID } }
        set { lock.withLock { _onResponseWithoutID = newValue } }
    }

    private var _onStderr: ((String) -> Void)?
    var onStderr: ((String) -> Void)? {
        get { lock.withLock { _onStderr } }
        set { lock.withLock { _onStderr = newValue } }
    }

    private var _onDisconnect: ((RuntimeDisconnectReason) -> Void)?
    var onDisconnect: ((RuntimeDisconnectReason) -> Void)? {
        get { lock.withLock { _onDisconnect } }
        set { lock.withLock { _onDisconnect = newValue } }
    }

    private var _onConnectionStateChanged: ((RuntimeConnectionState) -> Void)?
    var onConnectionStateChanged: ((RuntimeConnectionState) -> Void)? {
        get { lock.withLock { _onConnectionStateChanged } }
        set { lock.withLock { _onConnectionStateChanged = newValue } }
    }

    private var _onProtocolError: ((String) -> Void)?
    var onProtocolError: ((String) -> Void)? {
        get { lock.withLock { _onProtocolError } }
        set { lock.withLock { _onProtocolError = newValue } }
    }

    private var _onPayloadRecord: ((String) -> Void)?
    var onPayloadRecord: ((String) -> Void)? {
        get { lock.withLock { _onPayloadRecord } }
        set { lock.withLock { _onPayloadRecord = newValue } }
    }

    init(executableURL: URL,
         workingDirectory: URL,
         arguments: [String],
         environment: [String: String]) {
        process = PiProcess(configuration: PiProcess.Configuration(
            executableURL: executableURL,
            arguments: arguments,
            workingDirectory: workingDirectory,
            environment: environment
        ))
    }

    func start() throws {
        process.onEvent = { [weak self] event in
            self?.handleProcessEvent(event)
        }
        try process.start()
    }

    // MARK: - Commands

    func send(_ command: RPCCommand, timeout: TimeInterval = PiRPCClient.defaultTimeout) async throws -> RPCResponse {
        let id = nextRequestID()
        return try await sendAwaitingResponse(command.json(id: id), timeout: timeout)
    }

    /// Sends an already-built request object and waits for the response carrying
    /// the same `id`.
    ///
    /// `send(_:)` is the typed path the app uses. This exists so diagnostics and
    /// `Tools/SmokeTest` can probe the documented wire format directly — useful
    /// because Pi ignores unknown or misspelled fields instead of failing.
    func sendAwaitingResponse(_ payload: JSONValue,
                              timeout: TimeInterval = PiRPCClient.defaultTimeout) async throws -> RPCResponse {
        let id = payload.string("id") ?? nextRequestID()
        let name = payload.string("type") ?? "unknown"
        let data: Data
        do {
            data = try JSONCoding.line(payload)
        } catch {
            throw PiRPCError.encodingFailed(String(describing: error))
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                var scheduledTimeout: DispatchWorkItem?
                lock.lock()
                if isStopped {
                    lock.unlock()
                    continuation.resume(throwing: PiRPCError.notRunning)
                    return
                }
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pending[id] = continuation
                if timeout.isFinite {
                    let work = DispatchWorkItem { [weak self] in
                        self?.failPending(id: id, error: PiRPCError.timeout(command: name))
                    }
                    timeouts[id] = work
                    scheduledTimeout = work
                }
                let shouldRecord = _recordsPayloads
                let recordCallback = _onPayloadRecord
                lock.unlock()

                if let scheduledTimeout {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: scheduledTimeout)
                }

                if shouldRecord {
                    recordCallback?("→ \(payload.prettyDescription)")
                }
                process.write(data)
            }
        } onCancel: { [weak self] in
            self?.failPending(id: id, error: CancellationError())
        }
    }

    /// Fire-and-forget write used for `extension_ui_response` and other messages
    /// that have no response.
    func sendRaw(_ payload: JSONValue) {
        guard let data = try? JSONCoding.line(payload) else {
            onProtocolError?("Could not encode an outgoing RPC message.")
            return
        }
        if recordsPayloads {
            onPayloadRecord?("→ \(payload.prettyDescription)")
        }
        process.write(data)
    }

    func stop() {
        lock.lock()
        isStopped = true
        let continuations = pending.values
        let workItems = timeouts.values
        pending.removeAll()
        timeouts.removeAll()
        lock.unlock()
        for item in workItems { item.cancel() }
        for continuation in continuations { continuation.resume(throwing: PiRPCError.notRunning) }
        process.closeStdin()
        process.terminate()
    }

    // MARK: - Incoming

    private func handleProcessEvent(_ event: PiProcess.Event) {
        switch event {
        case .stdoutRecord(let data):
            handleRecord(data)
        case .stderrLine(let line):
            onStderr?(line)
        case .exited(let code, let reason):
            lock.lock()
            isStopped = true
            lock.unlock()
            failAllPending(error: .processExited(code: code))
            let mapped: RuntimeDisconnectReason = reason == .uncaughtSignal
                ? .uncaughtSignal(code)
                : .normalExit(code)
            onDisconnect?(mapped)
        case .writeFailed(let message):
            onProtocolError?("Failed to write to Pi: \(message)")
        case .protocolOverflow:
            onProtocolError?("A Pi RPC record exceeded the maximum record size and was discarded.")
        }
    }

    private func handleRecord(_ data: Data) {
        guard let json = try? JSONCoding.decode(data) else {
            let preview = String(data: data.prefix(200), encoding: .utf8) ?? "<binary>"
            onProtocolError?("Could not decode an RPC record: \(preview)")
            return
        }

        if recordsPayloads {
            onPayloadRecord?("← \(json.prettyDescription)")
        }

        if json.string("type") == "response" {
            let response = RPCResponse(json: json)
            if let id = response.id {
                complete(id: id, response: response)
            } else {
                onResponseWithoutID?(response)
            }
            return
        }

        let event = PiEvent(json: json)
        onEvent?(event, json)
    }

    // MARK: - Continuation bookkeeping

    private func complete(id: String, response: RPCResponse) {
        lock.lock()
        let continuation = pending.removeValue(forKey: id)
        let timeout = timeouts.removeValue(forKey: id)
        lock.unlock()
        timeout?.cancel()
        guard let continuation else { return }
        if response.success {
            continuation.resume(returning: response)
        } else {
            continuation.resume(throwing: PiRPCError.commandFailed(
                command: response.command,
                message: response.error ?? "Unknown error"
            ))
        }
    }

    private func failPending(id: String, error: Error) {
        lock.lock()
        let continuation = pending.removeValue(forKey: id)
        let timeout = timeouts.removeValue(forKey: id)
        lock.unlock()
        timeout?.cancel()
        continuation?.resume(throwing: error)
    }

    private func failAllPending(error: PiRPCError) {
        lock.lock()
        let continuations = pending.values
        let workItems = timeouts.values
        pending.removeAll()
        timeouts.removeAll()
        lock.unlock()
        for item in workItems { item.cancel() }
        for continuation in continuations { continuation.resume(throwing: error) }
    }

    private func nextRequestID() -> String {
        lock.lock()
        requestCounter += 1
        let counter = requestCounter
        lock.unlock()
        return "picode-\(counter)-\(UUID().uuidString.prefix(8))"
    }
}
