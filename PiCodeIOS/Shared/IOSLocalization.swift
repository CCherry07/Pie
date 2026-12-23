//
//  IOSLocalization.swift
//  PiCodeIOS
//
//  In-app language & appearance preferences, thread-safe locale resolution,
//  and localized domain labels matching desktop Pie's i18n architecture.
//

import Foundation
import PieCore
import SwiftUI
import Synchronization

enum IOSAppLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case system = "system"
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    var id: String { rawValue }

    var localeIdentifier: String? {
        switch self {
        case .system: return nil
        case .english: return "en"
        case .simplifiedChinese: return "zh-Hans"
        }
    }

    /// Native names for concrete languages so users can always recognize and
    /// switch back regardless of the active UI language; `.system` follows the
    /// active UI language.
    var displayName: String {
        switch self {
        case .system:
            return IOSL10n.string("System")
        case .english:
            return "English"
        case .simplifiedChinese:
            return "简体中文"
        }
    }
}

enum IOSAppAppearance: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var label: String {
        switch self {
        case .system: return IOSL10n.string("System")
        case .light: return IOSL10n.string("Light")
        case .dark: return IOSL10n.string("Dark")
        }
    }
}

enum IOSLocalization {
    private struct CacheState: Sendable {
        var language: IOSAppLanguage = .system
        var cachedSystemLocale: Locale?
        var observerInstalled: Bool = false
    }

    private static let stateStore = Mutex<CacheState>(CacheState())
    private static let englishLocale = Locale(identifier: "en")
    private static let chineseLocale = Locale(identifier: "zh-Hans")

    static let preferenceKey = "pieios.language"
    static let appearancePreferenceKey = "pieios.appearance"
    static let thinkingDisplayModePreferenceKey = "pieios.thinkingDisplayMode"
    static let dictationLocalePreferenceKey = "pieios.dictationLocale"
    static let dictationPreferOnDevicePreferenceKey = "pieios.dictationPreferOnDevice"
    static let supportedLocalizations = ["en", "zh-Hans"]

    static var currentLanguage: IOSAppLanguage {
        stateStore.withLock { $0.language }
    }

    static var effectiveLocale: Locale {
        let snapshot = stateStore.withLock { state -> (IOSAppLanguage, Locale?, Bool) in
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
            let resolved = resolveSystemLocale(preferredLanguages: Locale.preferredLanguages)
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

    static func resolveSystemLocale(
        preferredLanguages: [String],
        supportedLocalizations: [String] = supportedLocalizations,
        fallback: Locale = .autoupdatingCurrent
    ) -> Locale {
        let cleaned = preferredLanguages.filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return fallback }
        if let matched = Bundle.preferredLocalizations(
            from: supportedLocalizations,
            forPreferences: cleaned
        ).first {
            return Locale(identifier: matched)
        }
        return Locale(identifier: cleaned[0])
    }

    static func setLanguage(_ language: IOSAppLanguage) {
        stateStore.withLock { state in
            state.language = language
            if language == .system {
                state.cachedSystemLocale = nil
            }
        }
        PieCoreL10n.setLanguageIdentifier(language.rawValue)
    }

    static func loadLanguage(from defaults: UserDefaults = .standard) -> IOSAppLanguage {
        let raw = defaults.string(forKey: preferenceKey) ?? ""
        return IOSAppLanguage(rawValue: raw) ?? .system
    }

    static func saveLanguage(_ language: IOSAppLanguage, to defaults: UserDefaults = .standard) {
        setLanguage(language)
        defaults.set(language.rawValue, forKey: preferenceKey)
    }

    static func loadAppearance(from defaults: UserDefaults = .standard) -> IOSAppAppearance {
        let raw = defaults.string(forKey: appearancePreferenceKey) ?? ""
        return IOSAppAppearance(rawValue: raw) ?? .system
    }

    static func saveAppearance(_ appearance: IOSAppAppearance, to defaults: UserDefaults = .standard) {
        defaults.set(appearance.rawValue, forKey: appearancePreferenceKey)
    }

    static func loadThinkingDisplayMode(from defaults: UserDefaults = .standard) -> RemoteThinkingDisplayMode {
        let raw = defaults.string(forKey: thinkingDisplayModePreferenceKey) ?? ""
        return RemoteThinkingDisplayMode(rawValue: raw) ?? .summary
    }

    static func saveThinkingDisplayMode(_ mode: RemoteThinkingDisplayMode, to defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: thinkingDisplayModePreferenceKey)
    }

    static func loadDictationLocale(from defaults: UserDefaults = .standard) -> IOSSpeechLocaleOption {
        let raw = defaults.string(forKey: dictationLocalePreferenceKey) ?? ""
        return IOSSpeechLocaleOption(rawValue: raw) ?? .auto
    }

    static func saveDictationLocale(_ option: IOSSpeechLocaleOption, to defaults: UserDefaults = .standard) {
        defaults.set(option.rawValue, forKey: dictationLocalePreferenceKey)
    }

    static func loadDictationPreferOnDevice(from defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: dictationPreferOnDevicePreferenceKey) == nil {
            return true
        }
        return defaults.bool(forKey: dictationPreferOnDevicePreferenceKey)
    }

    static func saveDictationPreferOnDevice(_ prefer: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(prefer, forKey: dictationPreferOnDevicePreferenceKey)
    }
}

extension RemoteThinkingDisplayMode {
    var iosLabel: String {
        switch self {
        case .summary: return IOSL10n.string("Folded Summary")
        case .expanded: return IOSL10n.string("Expanded")
        case .hidden: return IOSL10n.string("Hidden")
        }
    }
}

enum IOSL10n {
    /// Resolves `resource` in the currently active in-app language.
    static func string(_ resource: LocalizedStringResource) -> String {
        var localized = resource
        localized.locale = IOSLocalization.effectiveLocale
        return String(localized: localized)
    }

    /// Resolves a localization value against an explicit locale and bundle.
    static func string(
        _ keyAndValue: String.LocalizationValue,
        locale: Locale = IOSLocalization.effectiveLocale,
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

    static func byteSize(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file).locale(IOSLocalization.effectiveLocale))
    }

    static func roleLabel(_ role: RemoteDeviceRole) -> String {
        switch role {
        case .owner: return string("Owner")
        case .approver: return string("Approver")
        case .observer: return string("Observer")
        }
    }

    static func platformLabel(_ platform: RemoteDevicePlatform) -> String {
        switch platform {
        case .ios: return "iOS"
        case .ipados: return "iPadOS"
        case .macos: return "macOS"
        case .cli: return "CLI"
        case .other: return string("Other")
        }
    }

    static func routeKindLabel(_ kind: HostRoute.Kind) -> String {
        switch kind {
        case .lanBonjour: return string("Bonjour LAN")
        case .lanDirect: return string("Local Network")
        case .tailscale: return "Tailscale"
        case .httpsCustom: return string("Custom HTTPS")
        case .relay: return string("Relay")
        }
    }

    static func profileLabel(_ profile: RemoteSessionProfile) -> String {
        switch profile {
        case .interactive: return string("Interactive")
        case .background: return string("Daemon")
        }
    }

    static func processDuration(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds)
        if clamped < 60 {
            if clamped < 10 {
                return String(format: "%.1fs", clamped)
            }
            return "\(Int(clamped.rounded()))s"
        }
        let mins = Int(clamped) / 60
        let secs = Int(clamped) % 60
        return secs == 0 ? "\(mins)m" : "\(mins)m \(secs)s"
    }

    static func localizedElapsedDuration(_ seconds: TimeInterval) -> String {
        let totalSeconds = max(1, Int(seconds.rounded()))
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        if mins == 0 {
            return string("\(secs)s")
        }
        if secs == 0 {
            return string("\(mins)m")
        }
        return string("\(mins)m \(secs)s")
    }

    /// Minimalist whole-turn summary headline matching desktop `ProcessFocusNarrator.turnFoldSummaryTitle`.
    static func turnFoldSummaryTitle(
        isThinkingOnly: Bool,
        duration: TimeInterval?,
        actionCount: Int
    ) -> String {
        if let duration, duration.isFinite, duration >= 0.5 {
            let formatted = localizedElapsedDuration(duration)
            if isThinkingOnly {
                return string("Thought for \(formatted)")
            }
            return string("Worked for \(formatted)")
        }
        if isThinkingOnly {
            return string("Thought")
        }
        if actionCount == 1 {
            return string("Worked · 1 step")
        }
        if actionCount > 1 {
            return string("Worked · \(actionCount) steps")
        }
        return string("Thought & worked")
    }

    static func runningToolVerb(for toolName: String) -> String {
        switch QuietFamily.of(toolName: toolName) {
        case .read: return string("Reading")
        case .search: return string("Searching")
        case .edit: return string("Editing")
        case .command: return string("Running")
        case .script: return string("Running script")
        case .web: return string("Browsing")
        case .todo: return string("Updating tasks")
        case .mcp: return string("Calling MCP")
        case .subagent: return string("Running subagent")
        case .thinking: return string("Thinking…")
        case nil: return toolName
        }
    }

    static func toolFamilyBadge(_ family: QuietFamily, count: Int) -> String {
        switch family {
        case .read:
            return count == 1 ? string("1 read") : string("\(count) reads")
        case .search:
            return count == 1 ? string("1 search") : string("\(count) searches")
        case .edit:
            return count == 1 ? string("1 edit") : string("\(count) edits")
        case .command:
            return count == 1 ? string("1 command") : string("\(count) commands")
        case .script:
            return count == 1 ? string("1 script") : string("\(count) scripts")
        case .web:
            return count == 1 ? string("1 web lookup") : string("\(count) web lookups")
        case .todo:
            return string("tasks")
        case .mcp:
            return count == 1 ? string("1 MCP call") : string("\(count) MCP calls")
        case .subagent:
            return count == 1 ? string("1 subagent") : string("\(count) subagents")
        case .thinking:
            return string("Thought")
        }
    }

    static func toolFamilySummary(_ counts: [(family: QuietFamily, count: Int)]) -> String {
        counts.prefix(3)
            .map { toolFamilyBadge($0.family, count: $0.count) }
            .joined(separator: " · ")
    }

    static func riskLabel(_ rawRisk: String) -> String {
        switch rawRisk.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "low": return string("Low risk")
        case "high": return string("High risk")
        default: return string("Review")
        }
    }

    static func localizeSystemMessage(_ raw: String) -> String {
        switch raw {
        case "Context compacted":
            return string("Context compacted")
        default:
            return raw
        }
    }

    static func localizeActionMessage(_ raw: String) -> String {
        switch raw {
        case "This device does not have session:write permission.":
            return string("This device does not have session:write permission.")
        case "This device lacks permission:mode scope.":
            return string("This device lacks permission:mode scope.")
        case "This device lacks approval:decide scope.":
            return string("This device lacks approval:decide scope.")
        case "Extension error":
            return string("Extension error")
        case "Not connected to remote host.":
            return string("Not connected to remote host.")
        case "Missing device token for remote host; please pair again.":
            return string("Missing device token for remote host; please pair again.")
        case "Device token missing; please re-pair this host.":
            return string("Device token missing; please re-pair this host.")
        case "Host has no configured routes.":
            return string("Host has no configured routes.")
        case "Unable to reach host":
            return string("Unable to reach host")
        case "Device token revoked.":
            return string("Device token revoked.")
        case "Could not reach any host route.":
            return string("Could not reach any host route.")
        case "Connecting":
            return string("Connecting…")
        default:
            if raw.hasPrefix("Session closed ("), raw.hasSuffix(")") {
                let reason = String(raw.dropFirst("Session closed (".count).dropLast())
                return string("Session closed (\(reason))")
            }
            return raw
        }
    }

    static func localizeError(_ error: Error) -> String {
        if let parseError = error as? RemotePairingURI.ParseError {
            switch parseError {
            case .invalidScheme:
                return string("Pairing URI must start with `pie-pair://v1`.")
            case .missingHostID:
                return string("Pairing URI is missing the `host` parameter.")
            case .invalidCode:
                return string("Pairing code must be a 6-digit number.")
            case .missingRoutes:
                return string("Pairing URI does not contain any valid host route URL.")
            }
        }
        if let supervisorError = error as? RemoteSupervisorError {
            switch supervisorError {
            case .notConnected:
                return string("Not connected to remote host.")
            case .missingToken:
                return string("Missing device token for remote host; please pair again.")
            case .timeout(let msg):
                return localizeActionMessage(msg)
            case .authRevoked(let msg):
                return localizeActionMessage(msg)
            case .remoteError(let code, let message):
                return string("Remote error (\(code)): \(message)")
            }
        }
        return localizeActionMessage(error.localizedDescription)
    }
}

// MARK: - Permission Mode Metadata (Desktop Parity)

/// Interactive tool permission mode matching desktop `PiPermissionMode` and
/// `pi_permissions::OwnerPermissionMode`.
enum IOSPermissionMode: String, CaseIterable, Identifiable, Hashable, Sendable {
    case plan = "plan"
    case dontAsk = "dont-ask"
    case `default` = "default"
    case acceptEdits = "accept-edits"
    case auto = "auto"
    case bypass = "bypass"

    var id: String { rawValue }

    /// Display order from safest / read-only at top to highest operational autonomy at bottom.
    static let popoverRiskOrder: [IOSPermissionMode] = [
        .plan,
        .dontAsk,
        .default,
        .acceptEdits,
        .auto,
        .bypass,
    ]

    init(wireValue: String) {
        let normalized = wireValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch normalized {
        case "plan":
            self = .plan
        case "dont-ask", "dont_ask", "dontask":
            self = .dontAsk
        case "accept-edits", "accept_edits", "acceptedits":
            self = .acceptEdits
        case "auto":
            self = .auto
        case "bypass", "bypass-permissions", "bypass_permissions", "bypasspermissions":
            self = .bypass
        default:
            self = .default
        }
    }

    init(_ mode: PiPermissionMode) {
        switch mode {
        case .plan: self = .plan
        case .dontAsk: self = .dontAsk
        case .default: self = .default
        case .acceptEdits: self = .acceptEdits
        case .auto: self = .auto
        case .bypass: self = .bypass
        }
    }

    var piPermissionMode: PiPermissionMode {
        switch self {
        case .plan: return .plan
        case .dontAsk: return .dontAsk
        case .default: return .default
        case .acceptEdits: return .acceptEdits
        case .auto: return .auto
        case .bypass: return .bypass
        }
    }

    var riskLevel: Int {
        switch self {
        case .plan: return 0
        case .dontAsk: return 0
        case .default: return 1
        case .acceptEdits: return 2
        case .auto: return 3
        case .bypass: return 4
        }
    }

    var shortLabel: String {
        switch self {
        case .plan: return IOSL10n.string("Plan")
        case .default: return IOSL10n.string("Ask")
        case .acceptEdits: return IOSL10n.string("Accept Edits")
        case .auto: return IOSL10n.string("Auto")
        case .dontAsk: return IOSL10n.string("Don't Ask")
        case .bypass: return IOSL10n.string("Bypass")
        }
    }

    var title: String {
        switch self {
        case .plan: return IOSL10n.string("Plan Mode")
        case .default: return IOSL10n.string("Default (Ask)")
        case .acceptEdits: return IOSL10n.string("Accept Edits")
        case .auto: return IOSL10n.string("Auto")
        case .dontAsk: return IOSL10n.string("Don't Ask")
        case .bypass: return IOSL10n.string("Bypass Permissions")
        }
    }

    var summary: String {
        switch self {
        case .plan:
            return IOSL10n.string("Read-only analysis and planning. All file writes and mutating shell commands are blocked.")
        case .default:
            return IOSL10n.string("Allow read-only operations automatically and ask before file edits, shell writes, or external tools.")
        case .acceptEdits:
            return IOSL10n.string("Auto-approve local file edits while still asking before non-readonly shell or external calls.")
        case .auto:
            return IOSL10n.string("Auto-approve routine development work while enforcing declarative rules and high-risk guardrails.")
        case .dontAsk:
            return IOSL10n.string("Fail closed without prompting. Only read-only tools and explicit allow rules may execute.")
        case .bypass:
            return IOSL10n.string("Skip approval prompts for local work while still enforcing explicit deny rules.")
        }
    }

    var symbolName: String {
        switch self {
        case .plan: return "checklist"
        case .default: return "shield"
        case .acceptEdits: return "pencil.line"
        case .auto: return "wand.and.stars"
        case .dontAsk: return "lock"
        case .bypass: return "lock.open"
        }
    }

    var tint: Color {
        switch self {
        case .plan: return IOSTheme.composerPermissionPlanTint
        case .dontAsk: return IOSTheme.composerPermissionDontAskTint
        case .default: return IOSTheme.composerPermissionAskTint
        case .acceptEdits: return IOSTheme.composerPermissionAcceptEditsTint
        case .auto: return IOSTheme.composerPermissionAutoTint
        case .bypass: return IOSTheme.composerPermissionBypassTint
        }
    }
}

// MARK: - String Helpers (Desktop Parity)

extension String {
    var iosPickerCapitalized: String {
        let brands = [
            "openai": "OpenAI",
            "openrouter": "OpenRouter",
            "deepseek": "DeepSeek",
            "xai": "xAI",
            "lmstudio": "LM Studio",
            "anthropic": "Anthropic",
            "google": "Google",
        ]
        if let brand = brands[lowercased()] { return brand }
        guard self == lowercased() else { return self }
        return split(separator: "-", omittingEmptySubsequences: false)
            .map { String($0).localizedCapitalized }
            .joined(separator: " ")
    }

    /// Localized display label for a model's reasoning effort level, matching desktop Pie.
    var iosLocalizedReasoningEffort: String {
        switch trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "off": return IOSL10n.string("Off")
        case "none": return IOSL10n.string("None")
        case "minimal", "min": return IOSL10n.string("Minimal")
        case "low": return IOSL10n.string("Low")
        case "medium", "med", "balanced": return IOSL10n.string("Medium")
        case "high": return IOSL10n.string("High")
        case "xhigh": return IOSL10n.string("XHigh")
        case "max": return IOSL10n.string("Max")
        case "ultra", "extreme": return IOSL10n.string("Ultra")
        default: return iosPickerCapitalized
        }
    }
}
