//
//  ExtensionUI.swift
//  PiCode
//
//  Model types for the extension UI sub-protocol: blocking dialogs, footer
//  status entries, widgets, notifications, and the explicit compatibility notes
//  for surfaces that only exist in Pi's TUI.
//

import Foundation

/// A blocking dialog requested by an extension. Exactly one is presented at a
/// time; the rest queue so extensions cannot steal focus from each other.
public struct ExtensionDialog: Identifiable, Equatable, Sendable {
    public var id: String
    public var request: ExtensionUIRequest
    /// Editable text for `.input` and `.editor` methods.
    public var draftText: String = ""
    /// Choice for `.select`.
    public var selection: String?
    /// Set when another queued dialog is shown while this one waits.
    public var queuedBehind: String?

    public init(
        id: String,
        request: ExtensionUIRequest,
        draftText: String = "",
        selection: String? = nil,
        queuedBehind: String? = nil
    ) {
        self.id = id
        self.request = request
        self.draftText = draftText
        self.selection = selection
        self.queuedBehind = queuedBehind
    }

    public var title: String {
        request.title ?? defaultTitle
    }

    public var defaultTitle: String {
        switch request.method {
        case .select: return PieCoreL10n.string("Choose an option")
        case .confirm: return PieCoreL10n.string("Confirm")
        case .input: return PieCoreL10n.string("Enter a value")
        case .editor: return PieCoreL10n.string("Edit text")
        default: return PieCoreL10n.string("Extension request")
        }
    }

    public var message: String? {
        guard let message = request.message, !message.isEmpty else { return nil }
        return message
    }
}

public struct ExtensionNotification: Identifiable, Equatable, Sendable {
    public enum Level: String, Sendable {
        case info
        case warning
        case error

        public var systemImage: String {
            switch self {
            case .info: return "information-circle"
            case .warning: return "alert-01"
            case .error: return "alert-01"
            }
        }
    }

    public var id = UUID()
    public var message: String
    public var level: Level = .info
    public var timestamp = Date()
    public var extensionPath: String?

    public init(
        id: UUID = UUID(),
        message: String,
        level: Level = .info,
        timestamp: Date = Date(),
        extensionPath: String? = nil
    ) {
        self.id = id
        self.message = message
        self.level = level
        self.timestamp = timestamp
        self.extensionPath = extensionPath
    }

    public var sourceName: String? {
        guard let extensionPath else { return nil }
        return (extensionPath as NSString).lastPathComponent
    }
}

/// One line in the session activity timeline. This is PiCode's own record of
/// runtime events (retries, compaction, errors) so the UI can explain *why*
/// something is happening without inventing information.
public struct ActivityEntry: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case connection
        case agentStart
        case agentEnd
        case settled
        case turn
        case tool
        case compaction
        case retry
        case summarizationRetry
        case queue
        case error
        case extensionError
        case extensionRequest
        case permission
        case notify
        case sessionChange

        public var systemImage: String {
            switch self {
            case .connection: return "flash"
            case .agentStart: return "play-circle"
            case .agentEnd: return "stop-circle"
            case .settled: return "checkmark-circle-01"
            case .turn: return "refresh"
            case .tool: return "wrench-01"
            case .compaction: return "shrink"
            case .retry: return "refresh"
            case .summarizationRetry: return "clock-01"
            case .queue: return "list-checks"
            case .error: return "alert-01"
            case .extensionError: return "puzzle"
            case .extensionRequest: return "message-question"
            case .permission: return "shield-01"
            case .notify: return "notification-01"
            case .sessionChange: return "arrow-swap-horizontal"
            }
        }
    }

    public var id = UUID()
    public var kind: Kind
    public var title: String
    public var detail: String?
    public var timestamp = Date()
    public var isError = false

    public init(
        id: UUID = UUID(),
        kind: Kind,
        title: String,
        detail: String? = nil,
        timestamp: Date = Date(),
        isError: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.timestamp = timestamp
        self.isError = isError
    }
}

/// Placements Pi's RPC widget protocol supports.
public enum WidgetPlacement: String, CaseIterable, Sendable {
    case aboveEditor
    case belowEditor

    public var label: String {
        self == .aboveEditor ? PieCoreL10n.string("Above composer") : PieCoreL10n.string("Below composer")
    }
}
