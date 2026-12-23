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
    private struct CacheState: Sendable {
        var language: AppLanguage = .system
        var cachedSystemLocale: Locale?
        var observerInstalled: Bool = false
    }

    private static let stateStore = Mutex<CacheState>(CacheState())
    private static let englishLocale = Locale(identifier: "en")
    private static let chineseLocale = Locale(identifier: "zh-Hans")

    static let preferenceKey = "picode.language"
    private static let appleLanguagesKey = "AppleLanguages"

    static var currentLanguage: AppLanguage {
        stateStore.withLock { $0.language }
    }

    static var effectiveLocale: Locale {
        let snapshot = stateStore.withLock { state -> (AppLanguage, Locale?, Bool) in
            let needsObserver = !state.observerInstalled && state.language == .system
            if needsObserver {
                state.observerInstalled = true
            }
            return (state.language, state.cachedSystemLocale, needsObserver)
        }

        if snapshot.2 {
            NotificationCenter.default.addObserver(
                forName: NSLocale.currentLocaleDidChangeNotification,
                object: nil,
                queue: nil
            ) { _ in
                invalidateSystemLocaleCache()
            }
        }

        switch snapshot.0 {
        case .english:
            return englishLocale
        case .simplifiedChinese:
            return chineseLocale
        case .system:
            if let cached = snapshot.1 {
                return cached
            }
            let globalLanguages = UserDefaults.standard
                .persistentDomain(forName: UserDefaults.globalDomain)?[appleLanguagesKey] as? [String]
            let resolved = resolveSystemLocale(globalPreferredLanguages: globalLanguages)
            stateStore.withLock { state in
                if state.language == .system {
                    state.cachedSystemLocale = resolved
                }
            }
            return resolved
        }
    }

    static func invalidateSystemLocaleCache() {
        stateStore.withLock { $0.cachedSystemLocale = nil }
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
        stateStore.withLock { state in
            state.language = language
            if language == .system {
                state.cachedSystemLocale = nil
            }
        }
        PieCoreL10n.setLanguageIdentifier(language.rawValue)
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
