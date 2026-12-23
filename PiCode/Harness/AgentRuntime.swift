//
//  AgentRuntime.swift
//  PiCode
//
//  The seam between a session controller and a coding-agent harness.
//
//  A controller owns exactly one `AgentRuntime`. The runtime owns the child
//  process (or process group) and speaks the harness's wire protocol. The
//  controller only ever sends the app's canonical commands and renders the
//  canonical events, so a new harness is a new adapter rather than a change to
//  the session UI.
//
//  Pi implements this directly over its RPC transport. Future harnesses can
//  register a builder with `AgentRuntimeFactory` and translate their own
//  protocols into the same command/event surface here.
//

import Foundation
import PieCore

/// One running harness. Not actor-isolated: adapters serialize their own I/O and
/// the controller hops to the main actor before touching UI state.
protocol AgentRuntime: AnyObject, Sendable {
    var descriptor: HarnessDescriptor { get }

    /// Unsolicited events, delivered on a background queue.
    var onEvent: ((PiEvent, JSONValue) -> Void)? { get set }
    /// Platform-independent runtime disconnect or process exit notification.
    var onDisconnect: ((RuntimeDisconnectReason) -> Void)? { get set }
    /// Live transport state transitions (used by remote WebSocket runtimes).
    var onConnectionStateChanged: ((RuntimeConnectionState) -> Void)? { get set }
    /// Diagnostics on stderr. Never protocol data.
    var onStderr: ((String) -> Void)? { get set }
    /// A framing/decoding problem worth surfacing.
    var onProtocolError: ((String) -> Void)? { get set }
    /// A response that could not be matched to a request.
    var onResponseWithoutID: ((RPCResponse) -> Void)? { get set }
    /// Raw payload capture for the diagnostics log. Off by default.
    var onPayloadRecord: ((String) -> Void)? { get set }
    var recordsPayloads: Bool { get set }

    /// Work to finish before `start`, off the main actor — reading a resumed
    /// chat's saved history, which for a long session is megabytes of JSON.
    func prepare() async
    func start() throws
    func stop()
    func send(_ command: RPCCommand, timeout: TimeInterval) async throws -> RPCResponse
    func sendRaw(_ payload: JSONValue)
}

extension AgentRuntime {
    func prepare() async {}
}

enum AgentRuntimeError: LocalizedError, Equatable {
    case notRunning
    case unsupported(command: String, harness: String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .notRunning:
            return L10n.string("The agent process is not running.")
        case .unsupported(let command, let harness):
            return L10n.string("\(harness) does not support `\(command)`.")
        case .failed(let message):
            return message
        }
    }
}

/// Inputs passed to a registered `AgentRuntimeFactory` builder.
struct AgentRuntimeLaunchContext: Sendable {
    var descriptor: HarnessDescriptor
    var installation: HarnessInstallation
    var projectPath: String
    var sessionFile: String?
    var sessionDirectory: String? = nil
    var workspacePreset: String? = nil
    var additionalDirectories: [String] = []
    var workingDirectoryOverride: String? = nil
    var systemPrompt: String?
    var model: String?
    var trustArguments: [String]
    var extraArguments: [String]
    var environment: [String: String]
}

/// Builds the right runtime for a harness. Built-in support includes `.pi`;
/// additional harnesses register their builders here without changing session UI.
enum AgentRuntimeFactory {
    typealias Builder = @Sendable (AgentRuntimeLaunchContext) -> any AgentRuntime

    private final class BuilderRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var builders: [HarnessID: Builder]

        init() {
            builders = [
                .pi: { context in
                    let arguments = HarnessLaunch.piFamilyArguments(
                        for: context.descriptor,
                        sessionFile: context.sessionFile,
                        sessionDirectory: context.sessionDirectory,
                        workspacePreset: context.workspacePreset,
                        additionalDirectories: context.additionalDirectories,
                        workingDirectoryOverride: context.workingDirectoryOverride,
                        systemPrompt: context.systemPrompt,
                        model: context.model,
                        trustArguments: context.trustArguments,
                        extra: context.extraArguments
                    )
                    let client = PiRPCClient(
                        executableURL: context.installation.executableURL,
                        workingDirectory: URL(fileURLWithPath: context.projectPath),
                        arguments: arguments,
                        environment: context.environment
                    )
                    client.descriptor = context.descriptor
                    return client
                }
            ]
        }

        func register(_ id: HarnessID, builder: @escaping Builder) {
            lock.lock()
            builders[id] = builder
            lock.unlock()
        }

        func builder(for id: HarnessID) -> Builder? {
            lock.lock()
            defer { lock.unlock() }
            return builders[id]
        }
    }

    private static let registry = BuilderRegistry()

    static func register(_ id: HarnessID, builder: @escaping Builder) {
        registry.register(id, builder: builder)
    }

    static func hasAdapter(for id: HarnessID) -> Bool {
        registry.builder(for: id) != nil
    }

    static func make(context: AgentRuntimeLaunchContext) -> any AgentRuntime {
        guard let builder = registry.builder(for: context.descriptor.id) else {
            return UnsupportedRuntime(
                descriptor: context.descriptor,
                installation: context.installation
            )
        }
        return builder(context)
    }

    static func make(descriptor: HarnessDescriptor,
                     installation: HarnessInstallation,
                     projectPath: String,
                     sessionFile: String?,
                     sessionDirectory: String? = nil,
                     workspacePreset: String? = nil,
                     additionalDirectories: [String] = [],
                     workingDirectoryOverride: String? = nil,
                     systemPrompt: String?,
                     model: String?,
                     trustArguments: [String],
                     extraArguments: [String],
                     environment: [String: String]) -> any AgentRuntime {
        make(context: AgentRuntimeLaunchContext(
            descriptor: descriptor,
            installation: installation,
            projectPath: projectPath,
            sessionFile: sessionFile,
            sessionDirectory: sessionDirectory,
            workspacePreset: workspacePreset,
            additionalDirectories: additionalDirectories,
            workingDirectoryOverride: workingDirectoryOverride,
            systemPrompt: systemPrompt,
            model: model,
            trustArguments: trustArguments,
            extraArguments: extraArguments,
            environment: environment
        ))
    }
}

/// Placeholder runtime for harnesses whose adapter is not implemented. It starts
/// nothing and fails every command with a clear reason instead of pretending.
final class UnsupportedRuntime: AgentRuntime, @unchecked Sendable {
    let descriptor: HarnessDescriptor
    private let installation: HarnessInstallation

    var onEvent: ((PiEvent, JSONValue) -> Void)?
    var onDisconnect: ((RuntimeDisconnectReason) -> Void)?
    var onConnectionStateChanged: ((RuntimeConnectionState) -> Void)?
    var onStderr: ((String) -> Void)?
    var onProtocolError: ((String) -> Void)?
    var onResponseWithoutID: ((RPCResponse) -> Void)?
    var onPayloadRecord: ((String) -> Void)?
    var recordsPayloads = false

    init(descriptor: HarnessDescriptor, installation: HarnessInstallation) {
        self.descriptor = descriptor
        self.installation = installation
    }

    func start() throws {
        throw AgentRuntimeError.unsupported(command: "start", harness: descriptor.displayName)
    }

    func stop() {}

    func send(_ command: RPCCommand, timeout: TimeInterval) async throws -> RPCResponse {
        throw AgentRuntimeError.unsupported(command: command.name, harness: descriptor.displayName)
    }

    func sendRaw(_ payload: JSONValue) {}
}
