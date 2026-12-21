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
struct ExtensionDialog: Identifiable, Equatable {
    var id: String
    var request: ExtensionUIRequest
    /// Editable text for `.input` and `.editor` methods.
    var draftText: String = ""
    /// Choice for `.select`.
    var selection: String?
    /// Set when another queued dialog is shown while this one waits.
    var queuedBehind: String?

    var title: String {
        request.title ?? defaultTitle
    }

    var defaultTitle: String {
        switch request.method {
        case .select: return L10n.string("Choose an option")
        case .confirm: return L10n.string("Confirm")
        case .input: return L10n.string("Enter a value")
        case .editor: return L10n.string("Edit text")
        default: return L10n.string("Extension request")
        }
    }

    var message: String? {
        guard let message = request.message, !message.isEmpty else { return nil }
        return message
    }
}

struct ExtensionNotification: Identifiable, Equatable {
    enum Level: String {
        case info
        case warning
        case error

        var systemImage: String {
            switch self {
            case .info: return "information-circle"
            case .warning: return "alert-01"
            case .error: return "alert-01"
            }
        }
    }

    var id = UUID()
    var message: String
    var level: Level = .info
    var timestamp = Date()
    var extensionPath: String?

    var sourceName: String? {
        guard let extensionPath else { return nil }
        return (extensionPath as NSString).lastPathComponent
    }
}

/// One line in the session activity timeline. This is PiCode's own record of
/// runtime events (retries, compaction, errors) so the UI can explain *why*
/// something is happening without inventing information.
struct ActivityEntry: Identifiable, Equatable {
    enum Kind: String {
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

        var systemImage: String {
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

    var id = UUID()
    var kind: Kind
    var title: String
    var detail: String?
    var timestamp = Date()
    var isError = false
}

/// Placements Pi's RPC widget protocol supports.
enum WidgetPlacement: String, CaseIterable {
    case aboveEditor
    case belowEditor

    var label: String {
        self == .aboveEditor ? L10n.string("Above composer") : L10n.string("Below composer")
    }
}
