//
//  ComposerKeyArbitrator.swift
//  PiCode
//
//  Pure key-and-IME arbitration logic for the composer editor.
//
//  Kept independent of AppKit views and STTextView so unit/smoke tests can
//  exhaustively exercise IME precedence, suggestion navigation, and send-key
//  chords without spinning up a window server.
//

import Foundation

struct ComposerKeyEvent: Equatable, Sendable {
    enum Key: Equatable, Sendable {
        case returnKey
        case tab
        case escape
        case upArrow
        case downArrow
        case other
    }

    struct Modifiers: OptionSet, Equatable, Sendable {
        let rawValue: Int

        static let shift = Modifiers(rawValue: 1 << 0)
        static let option = Modifiers(rawValue: 1 << 1)
        static let command = Modifiers(rawValue: 1 << 2)
    }

    var key: Key
    var modifiers: Modifiers

    init(key: Key, modifiers: Modifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }
}

enum ComposerKeyAction: Equatable, Sendable {
    case passThrough
    case insertNewline
    case send
    case followUp
    case acceptSuggestion
    case moveSuggestion(Int)
    case dismissSuggestions
    case escape
}

enum ComposerKeyArbitrator {
    /// Resolves a key event according to strict precedence:
    /// 1. Active IME composition (`hasMarkedText == true`) always passes through.
    /// 2. Open suggestion list captures Return/Tab, Up/Down, and Escape.
    /// 3. Option + Return queues a follow-up prompt.
    /// 4. Shift + Return always inserts a newline.
    /// 5. Return / Command + Return sends or inserts a newline per `sendKey`.
    /// 6. Escape notifies the composer to interrupt or handle cancel.
    static func resolve(
        key: ComposerKeyEvent,
        hasMarkedText: Bool,
        suggestionsActive: Bool,
        sendKey: PreferencesStore.SendKey
    ) -> ComposerKeyAction {
        if hasMarkedText {
            return .passThrough
        }

        if suggestionsActive {
            switch key.key {
            case .returnKey, .tab:
                return .acceptSuggestion
            case .upArrow:
                return .moveSuggestion(-1)
            case .downArrow:
                return .moveSuggestion(1)
            case .escape:
                return .dismissSuggestions
            case .other:
                return .passThrough
            }
        }

        switch key.key {
        case .returnKey:
            if key.modifiers.contains(.option) {
                return .followUp
            }
            if key.modifiers.contains(.shift) {
                return .insertNewline
            }
            switch sendKey {
            case .returnKey:
                return key.modifiers.contains(.command) ? .insertNewline : .send
            case .commandReturn:
                return key.modifiers.contains(.command) ? .send : .insertNewline
            }

        case .escape:
            return .escape

        case .tab, .upArrow, .downArrow, .other:
            return .passThrough
        }
    }
}
