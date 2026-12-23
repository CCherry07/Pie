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

/// One running harness. Not actor-isolated: adapters serialize their own I/O and
/// the controller hops to the main actor before touching UI state.
public protocol AgentRuntime: AnyObject, Sendable {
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
    func resubscribe() async
    func start() throws
    func stop()
    func send(_ command: RPCCommand, timeout: TimeInterval) async throws -> RPCResponse
    func sendRaw(_ payload: JSONValue)
}

extension AgentRuntime {
    public func prepare() async {}
    public func resubscribe() async {}
}

public enum PiRPCDefaults {
    /// Default timeout for RPC commands that should answer promptly. Long-running
    /// commands (bash, compact, export) opt out with `timeout: .infinity`.
    public static let defaultTimeout: TimeInterval = 60
}

public enum PiRPCError: LocalizedError, Equatable, Sendable {
    case notRunning
    case encodingFailed(String)
    case timeout(command: String)
    case processExited(code: Int32)
    case commandFailed(command: String, message: String)

    public var errorDescription: String? {
        switch self {
        case .notRunning:
            return PieCoreL10n.string("The Pi process is not running.")
        case .encodingFailed(let detail):
            return PieCoreL10n.string("Could not encode the RPC command: \(detail)")
        case .timeout(let command):
            return PieCoreL10n.string("Pi did not answer `\(command)` in time.")
        case .processExited(let code):
            return PieCoreL10n.string("Pi exited with status \(code).")
        case .commandFailed(let command, let message):
            return PieCoreL10n.string("`\(command)` failed: \(message)")
        }
    }
}

public enum AgentRuntimeError: LocalizedError, Equatable, Sendable {
    case notRunning
    case unsupported(command: String, harness: String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .notRunning:
            return PieCoreL10n.string("The agent process is not running.")
        case .unsupported(let command, let harness):
            return PieCoreL10n.string("\(harness) does not support `\(command)`.")
        case .failed(let message):
            return message
        }
    }
}

/// Inputs passed to a registered `AgentRuntimeFactory` builder.
public struct AgentRuntimeLaunchContext: Sendable {
    public var descriptor: HarnessDescriptor
    public var installation: HarnessInstallation
    public var projectPath: String
    public var sessionFile: String?
    public var sessionDirectory: String? = nil
    public var workspacePreset: String? = nil
    public var additionalDirectories: [String] = []
    public var workingDirectoryOverride: String? = nil
    public var systemPrompt: String?
    public var model: String?
    public var trustArguments: [String]
    public var extraArguments: [String]
    public var environment: [String: String]

    public init(
        descriptor: HarnessDescriptor,
        installation: HarnessInstallation,
        projectPath: String,
        sessionFile: String? = nil,
        sessionDirectory: String? = nil,
        workspacePreset: String? = nil,
        additionalDirectories: [String] = [],
        workingDirectoryOverride: String? = nil,
        systemPrompt: String? = nil,
        model: String? = nil,
        trustArguments: [String],
        extraArguments: [String],
        environment: [String: String]
    ) {
        self.descriptor = descriptor
        self.installation = installation
        self.projectPath = projectPath
        self.sessionFile = sessionFile
        self.sessionDirectory = sessionDirectory
        self.workspacePreset = workspacePreset
        self.additionalDirectories = additionalDirectories
        self.workingDirectoryOverride = workingDirectoryOverride
        self.systemPrompt = systemPrompt
        self.model = model
        self.trustArguments = trustArguments
        self.extraArguments = extraArguments
        self.environment = environment
    }
}

/// Builds the right runtime for a harness. Built-in support includes `.pi`;
/// additional harnesses register their builders here without changing session UI.
public enum AgentRuntimeFactory {
    public typealias Builder = @Sendable (AgentRuntimeLaunchContext) -> any AgentRuntime

    private final class BuilderRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var builders: [HarnessID: Builder]

        public init() {
            builders = [:]
        }

        public func register(_ id: HarnessID, builder: @escaping Builder) {
            lock.lock()
            builders[id] = builder
            lock.unlock()
        }

        public func builder(for id: HarnessID) -> Builder? {
            lock.lock()
            defer { lock.unlock() }
            return builders[id]
        }
    }

    private static let registry = BuilderRegistry()

    public static func register(_ id: HarnessID, builder: @escaping Builder) {
        registry.register(id, builder: builder)
    }

    public static func hasAdapter(for id: HarnessID) -> Bool {
        registry.builder(for: id) != nil
    }

    public static func make(context: AgentRuntimeLaunchContext) -> any AgentRuntime {
        guard let builder = registry.builder(for: context.descriptor.id) else {
            return UnsupportedRuntime(
                descriptor: context.descriptor,
                installation: context.installation
            )
        }
        return builder(context)
    }

    public static func make(descriptor: HarnessDescriptor,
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
public final class UnsupportedRuntime: AgentRuntime, @unchecked Sendable {
    public let descriptor: HarnessDescriptor
    private let installation: HarnessInstallation

    public var onEvent: ((PiEvent, JSONValue) -> Void)?
    public var onDisconnect: ((RuntimeDisconnectReason) -> Void)?
    public var onConnectionStateChanged: ((RuntimeConnectionState) -> Void)?
    public var onStderr: ((String) -> Void)?
    public var onProtocolError: ((String) -> Void)?
    public var onResponseWithoutID: ((RPCResponse) -> Void)?
    public var onPayloadRecord: ((String) -> Void)?
    public var recordsPayloads = false

    public init(descriptor: HarnessDescriptor, installation: HarnessInstallation) {
        self.descriptor = descriptor
        self.installation = installation
    }

    public func start() throws {
        throw AgentRuntimeError.unsupported(command: "start", harness: descriptor.displayName)
    }

    public func stop() {}

    public func send(_ command: RPCCommand, timeout: TimeInterval) async throws -> RPCResponse {
        throw AgentRuntimeError.unsupported(command: command.name, harness: descriptor.displayName)
    }

    public func sendRaw(_ payload: JSONValue) {}
}
