//
//  Localization.swift
//  PiCode
//
//  In-app language selection and thread-safe localization helpers.
//
//  SwiftUI views receive the active locale through `.environment(\.locale, ...)`.
//  Non-SwiftUI surfaces (menu commands, model labels, formatters, `LocalizedError`)
//  resolve strings through `L10n.string(...)`, which takes `LocalizedStringResource`
//  so Xcode's `SWIFT_EMIT_LOC_STRINGS` extracts every call site automatically into
//  `Localizable.xcstrings` while standalone `swiftc` smoke tests fall back to the
//  English source copy without requiring Xcode symbol code generation.
//

import Foundation
import Synchronization

enum AppLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case system = "system"
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    var id: String { rawValue }

    /// The BCP-47 identifier written to `AppleLanguages`, or `nil` when following macOS.
    var localeIdentifier: String? {
        switch self {
        case .system: return nil
        case .english: return "en"
        case .simplifiedChinese: return "zh-Hans"
        }
    }

    /// Native names for concrete languages so a user can always recognize and
    /// switch back regardless of the active UI language; `.system` follows the
    /// active UI language.
    var displayName: String {
        switch self {
        case .system:
            return L10n.string("System")
        case .english:
            return "English"
        case .simplifiedChinese:
            return "简体中文"
        }
    }
}

enum AppLocalization {
    private static let languageStore = Mutex<AppLanguage>(.system)

    static let preferenceKey = "picode.language"
    private static let appleLanguagesKey = "AppleLanguages"

    static var currentLanguage: AppLanguage {
        languageStore.withLock { $0 }
    }

    static var effectiveLocale: Locale {
        switch currentLanguage {
        case .english:
            return Locale(identifier: "en")
        case .simplifiedChinese:
            return Locale(identifier: "zh-Hans")
        case .system:
            let globalLanguages = UserDefaults.standard
                .persistentDomain(forName: UserDefaults.globalDomain)?[appleLanguagesKey] as? [String]
            return resolveSystemLocale(globalPreferredLanguages: globalLanguages)
        }
    }

    static let supportedLocalizations = ["en", "zh-Hans"]

    /// Resolves macOS's actual system language independent of any app-level
    /// `AppleLanguages` override left over from an earlier launch, honoring
    /// secondary preferred languages when the primary macOS language isn't
    /// directly localized by the app.
    static func resolveSystemLocale(
        globalPreferredLanguages: [String]?,
        supportedLocalizations: [String] = supportedLocalizations,
        fallback: Locale = .autoupdatingCurrent
    ) -> Locale {
        let preferred = (globalPreferredLanguages ?? []).filter { !$0.isEmpty }
        guard !preferred.isEmpty else { return fallback }
        if let matched = Bundle.preferredLocalizations(
            from: supportedLocalizations,
            forPreferences: preferred
        ).first {
            return Locale(identifier: matched)
        }
        return Locale(identifier: preferred[0])
    }

    static func setLanguage(_ language: AppLanguage) {
        languageStore.withLock { $0 = language }
    }

    static func apply(_ language: AppLanguage, to defaults: UserDefaults) {
        setLanguage(language)
        defaults.set(language.rawValue, forKey: preferenceKey)
        if let identifier = language.localeIdentifier {
            defaults.set([identifier], forKey: appleLanguagesKey)
        } else {
            defaults.removeObject(forKey: appleLanguagesKey)
        }
    }
}

enum L10n {
    /// Resolves `resource` in the currently active in-app language.
    static func string(_ resource: LocalizedStringResource) -> String {
        var localized = resource
        localized.locale = AppLocalization.effectiveLocale
        return String(localized: localized)
    }

    /// Resolves a localization value against an explicit locale and bundle
    /// (used for bundle-backed tests and explicit locale formatting).
    static func string(
        _ keyAndValue: String.LocalizationValue,
        locale: Locale = AppLocalization.effectiveLocale,
        table: String? = nil,
        bundle: Bundle = .main
    ) -> String {
        let bundleDescription: LocalizedStringResource.BundleDescription =
            bundle == .main ? .main : .atURL(bundle.bundleURL)
        let resource = LocalizedStringResource(
            keyAndValue,
            table: table,
            locale: locale,
            bundle: bundleDescription
        )
        return String(localized: resource)
    }
}
