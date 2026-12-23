//
//  PieCoreLocalization.swift
//  PieCore
//
//  Cross-platform thread-safe runtime localization for PieCore (macOS 15+ & iOS 18+).
//  Host apps (`PiCode` and `PiCodeIOS`) call `PieCoreL10n.setLanguage(_:)` whenever
//  the user changes language so core error, status, and transcript labels update live.
//

import Foundation
import Synchronization

public enum PieCoreLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case system = "system"
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    public var id: String { rawValue }
}

public enum PieCoreL10n {
    private struct State: Sendable {
        var language: PieCoreLanguage = .system
    }

    private static let store = Mutex<State>(State())
    private static let englishLocale = Locale(identifier: "en")
    private static let chineseLocale = Locale(identifier: "zh-Hans")

    public static var currentLanguage: PieCoreLanguage {
        store.withLock { $0.language }
    }

    public static var effectiveLocale: Locale {
        switch currentLanguage {
        case .english:
            return englishLocale
        case .simplifiedChinese:
            return chineseLocale
        case .system:
            let matched = Bundle.preferredLocalizations(
                from: ["en", "zh-Hans"],
                forPreferences: Locale.preferredLanguages
            ).first
            return Locale(identifier: matched ?? "en")
        }
    }

    public static func setLanguage(_ language: PieCoreLanguage) {
        store.withLock { $0.language = language }
    }

    public static func setLanguageIdentifier(_ rawValue: String) {
        setLanguage(PieCoreLanguage(rawValue: rawValue) ?? .system)
    }

    public static func dynamicString(
        _ key: String,
        locale: Locale = effectiveLocale
    ) -> String {
        let resource = LocalizedStringResource(
            String.LocalizationValue(key),
            locale: locale,
            bundle: .atURL(Bundle.module.bundleURL)
        )
        return String(localized: resource)
    }

    public static func string(
        _ keyAndValue: String.LocalizationValue,
        locale: Locale = effectiveLocale
    ) -> String {
        let resource = LocalizedStringResource(
            keyAndValue,
            locale: locale,
            bundle: .atURL(Bundle.module.bundleURL)
        )
        return String(localized: resource)
    }
}
