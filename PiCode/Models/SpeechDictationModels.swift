//
//  SpeechDictationModels.swift
//  PiCode
//
//  Zero-dependency pure models and deterministic text-merging helpers for
//  native Apple Speech offline dictation (Stage 9B).
//

import Foundation

enum SpeechDictationState: Equatable, Sendable {
    case idle
    case requestingPermission(targetID: String)
    case listening(targetID: String, onDevice: Bool)
    case error(String)

    var activeTargetID: String? {
        switch self {
        case .requestingPermission(let id), .listening(let id, _):
            return id
        case .idle, .error:
            return nil
        }
    }

    var isListening: Bool {
        if case .listening = self { return true }
        return false
    }

    var isOnDeviceListening: Bool {
        if case .listening(_, let onDevice) = self { return onDevice }
        return false
    }
}

struct SpeechDictationCapability: Equatable, Sendable {
    var localeIdentifier: String
    var isAvailable: Bool
    var supportsOnDevice: Bool
}

enum SpeechDictationLocaleOption: String, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case enUS = "en-US"
    case zhCN = "zh-CN"
    case zhTW = "zh-TW"
    case jaJP = "ja-JP"
    case koKR = "ko-KR"
    case deDE = "de-DE"
    case frFR = "fr-FR"
    case esES = "es-ES"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return L10n.string("Match app / system language")
        case .enUS: return "English (US)"
        case .zhCN: return "中文（简体）"
        case .zhTW: return "中文（繁體）"
        case .jaJP: return "日本語"
        case .koKR: return "한국어"
        case .deDE: return "Deutsch"
        case .frFR: return "Français"
        case .esES: return "Español"
        }
    }

    static func resolveLocale(identifier: String, appLocale: Locale) -> Locale {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "auto" {
            let appID = appLocale.identifier
            if appID.lowercased().hasPrefix("zh") {
                return Locale(identifier: "zh-CN")
            }
            if appID.lowercased().hasPrefix("en") {
                return Locale(identifier: "en-US")
            }
            return appLocale
        }
        return Locale(identifier: trimmed)
    }
}

enum SpeechDictationTextMerger {
    /// Splits `text` cleanly at an optional UTF-16 offset (falling back to appending at the end).
    static func slice(text: String, utf16Offset: Int?) -> (prefix: String, suffix: String) {
        guard let utf16Offset else {
            return (text, "")
        }
        let ns = text as NSString
        let clamped = max(0, min(utf16Offset, ns.length))
        let prefix = ns.substring(to: clamped)
        let suffix = ns.substring(from: clamped)
        return (prefix, suffix)
    }

    /// Merges live or finalized dictated text between `prefix` and `suffix` with
    /// smart ASCII/CJK boundary spacing so inserting mid-sentence or appending
    /// never creates ugly double spaces or glued Latin words.
    static func merge(prefix: String, spoken: String, suffix: String) -> String {
        let cleanedSpoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedSpoken.isEmpty else {
            return prefix + suffix
        }

        var result = prefix
        if let left = prefix.unicodeScalars.last,
           let right = cleanedSpoken.unicodeScalars.first,
           needsSpaceBetween(left: left, right: right) {
            result.append(" ")
        }
        result.append(cleanedSpoken)

        if let left = cleanedSpoken.unicodeScalars.last,
           let right = suffix.unicodeScalars.first,
           needsSpaceBetween(left: left, right: right) {
            result.append(" ")
        }
        result.append(suffix)
        return result
    }

    static func needsSpaceBetween(left: UnicodeScalar, right: UnicodeScalar) -> Bool {
        if CharacterSet.whitespacesAndNewlines.contains(left) ||
           CharacterSet.whitespacesAndNewlines.contains(right) {
            return false
        }
        // Avoid adding spaces around opening/closing brackets or sentence punctuation.
        let noSpaceAfterLeft = CharacterSet(charactersIn: "([{\"“‘/\\@#")
        let noSpaceBeforeRight = CharacterSet(charactersIn: ".,!?;:)]}\"”’、。，！？；：")
        if noSpaceAfterLeft.contains(left) || noSpaceBeforeRight.contains(right) {
            return false
        }
        // Only insert a space when at least one side is non-CJK ASCII/Latin word or terminal punctuation.
        if isCJK(left) && isCJK(right) {
            return false
        }
        let leftIsWordOrEndPunct = isASCIIWordOrTerminalPunct(left)
        let rightIsWord = isASCIIWord(right)
        if leftIsWordOrEndPunct && rightIsWord {
            return true
        }
        return false
    }

    private static func isASCIIWord(_ s: UnicodeScalar) -> Bool {
        (s.value >= 0x30 && s.value <= 0x39)
            || (s.value >= 0x41 && s.value <= 0x5A)
            || (s.value >= 0x61 && s.value <= 0x7A)
    }

    private static func isASCIIWordOrTerminalPunct(_ s: UnicodeScalar) -> Bool {
        isASCIIWord(s) || s == "." || s == "," || s == "!" || s == "?" || s == ";" || s == ":"
    }

    private static func isCJK(_ s: UnicodeScalar) -> Bool {
        switch s.value {
        case 0x3040...0x30FF, // Hiragana & Katakana
             0x3400...0x4DBF, // CJK Extension A
             0x4E00...0x9FFF, // CJK Unified Ideographs
             0xAC00...0xD7AF, // Hangul Syllables
             0xF900...0xFAFF, // CJK Compatibility Ideographs
             0xFF00...0xFFEF: // Fullwidth forms
            return true
        default:
            return false
        }
    }
}
