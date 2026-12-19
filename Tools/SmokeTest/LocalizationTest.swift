//
//  LocalizationTest.swift
//  PiCode (smoke test)
//
//  Verifies AppLanguage, AppLocalization, L10n, PreferencesStore language sync,
//  NSGlobalDomain fallback for `.system`, Formatters locale awareness, and
//  concurrent Swift 6 access.
//
//      ./Tools/SmokeTest/run-localization.sh
//

import Foundation

@main
enum LocalizationTest {
    static func main() async {
        setbuf(stdout, nil)
        let exitCode = await run()
        exit(exitCode)
    }
}

@MainActor
private func run() async -> Int32 {
    var failures = 0
    func check(_ name: String, _ condition: Bool, _ detail: String = "") {
        if condition {
            print("  ok   \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        } else {
            failures += 1
            print("  FAIL \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        }
    }

    print("== AppLanguage cases and display names ==")
    check("allCases order is system, english, simplifiedChinese",
          AppLanguage.allCases == [.system, .english, .simplifiedChinese])
    check("rawValues match spec",
          AppLanguage.system.rawValue == "system"
            && AppLanguage.english.rawValue == "en"
            && AppLanguage.simplifiedChinese.rawValue == "zh-Hans")
    check("english native displayName is English", AppLanguage.english.displayName == "English")
    check("simplifiedChinese native displayName is 简体中文", AppLanguage.simplifiedChinese.displayName == "简体中文")
    AppLocalization.setLanguage(.english)
    check("system displayName resolves to System in standalone fallback",
          AppLanguage.system.displayName == "System", AppLanguage.system.displayName)

    print("\n== PreferencesStore language persistence and AppleLanguages sync ==")
    let suiteName = "picode.localization.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = PreferencesStore(defaults: defaults)
    check("default language is .system", store.language == .system)

    store.language = .simplifiedChinese
    store.persist()
    check("AppLocalization updates to simplifiedChinese", AppLocalization.currentLanguage == .simplifiedChinese)
    check("effectiveLocale is zh-Hans", store.effectiveLocale.identifier == "zh-Hans", store.effectiveLocale.identifier)
    check("UserDefaults persists picode.language", defaults.string(forKey: "picode.language") == "zh-Hans")
    check("AppleLanguages synced to [zh-Hans]", defaults.stringArray(forKey: "AppleLanguages") == ["zh-Hans"])

    let reloaded = PreferencesStore(defaults: defaults)
    check("reloaded PreferencesStore restores simplifiedChinese", reloaded.language == .simplifiedChinese)

    reloaded.language = .english
    reloaded.persist()
    check("AppleLanguages synced to [en]", defaults.stringArray(forKey: "AppleLanguages") == ["en"])
    check("effectiveLocale is en", reloaded.effectiveLocale.identifier == "en", reloaded.effectiveLocale.identifier)

    reloaded.language = .system
    reloaded.persist()
    check("AppleLanguages override removed from suite domain when switching back to .system",
          defaults.persistentDomain(forName: suiteName)?["AppleLanguages"] == nil)
    check("UserDefaults persists system", defaults.string(forKey: "picode.language") == "system")

    print("\n== NSGlobalDomain resolution for .system after override ==")
    let englishFromGlobal = AppLocalization.resolveSystemLocale(
        globalPreferredLanguages: ["en-US", "zh-Hans-CN"],
        fallback: Locale(identifier: "zh-Hans")
    )
    check("prefers NSGlobalDomain English over stale zh-Hans fallback",
          englishFromGlobal.identifier.hasPrefix("en"), englishFromGlobal.identifier)

    let zhFromGlobal = AppLocalization.resolveSystemLocale(
        globalPreferredLanguages: ["zh-Hans-CN", "en-US"],
        fallback: Locale(identifier: "en")
    )
    check("prefers NSGlobalDomain zh-Hans over stale en fallback",
          zhFromGlobal.identifier.hasPrefix("zh-Hans"), zhFromGlobal.identifier)

    let fallbackUsed = AppLocalization.resolveSystemLocale(
        globalPreferredLanguages: nil,
        fallback: Locale(identifier: "en_GB")
    )
    check("falls back when NSGlobalDomain has no AppleLanguages",
          fallbackUsed.identifier == "en_GB", fallbackUsed.identifier)

    print("\n== L10n interpolation and standalone CLI fallback ==")
    AppLocalization.setLanguage(.english)
    let targetName = "demo"
    let interpolated = L10n.string("Delete \(targetName)?")
    check("L10n.string interpolates values cleanly", interpolated == "Delete demo?", interpolated)

    print("\n== Formatters respect AppLocalization ==")
    let now = Date()
    check("Format.relativeTime now", Format.relativeTime(now, now: now) == "now")
    check("Format.dayHeading today", Format.dayHeading(now) == "Today")
    check("Format.lineCount singular", Format.lineCount(1) == "1 line")
    check("Format.lineCount plural", Format.lineCount(42) == "42 lines")

    print("\n== PaletteCommand bilingual search matching ==")
    AppLocalization.setLanguage(.simplifiedChinese)
    check("PaletteCommand matches English title even when language is Chinese",
          PaletteCommand.compactContext.matches(query: "compact"))
    check("PaletteCommand matches trimmed mixed-case English query",
          PaletteCommand.compactContext.matches(query: "  COMPACT  "))
    check("PaletteCommand matches English group label",
          PaletteCommand.toggleSidebar.matches(query: "view"))
    check("PaletteCommand rejects unrelated query",
          !PaletteCommand.compactContext.matches(query: "xyz-unrelated"))
    check("PaletteCommand englishTitle stays English",
          PaletteCommand.compactContext.englishTitle == "Compact Context")
    AppLocalization.setLanguage(.english)

    print("\n== HarnessDescriptor & LocalizedError dynamic localization ==")
    AppLocalization.setLanguage(.english)
    let piDescriptor = HarnessDescriptor.descriptor(for: .pi)
    check("HarnessDescriptor.localizedTagline returns non-empty copy",
          !piDescriptor.localizedTagline.isEmpty, piDescriptor.localizedTagline)
    check("HarnessDescriptor.localizedSupportNote returns copy for ohMyPi",
          HarnessDescriptor.descriptor(for: .ohMyPi).localizedSupportNote != nil)
    check("AgentRuntimeError.notRunning localized description",
          AgentRuntimeError.notRunning.errorDescription == "The agent process is not running.")
    check("PiRPCError.notRunning localized description",
          PiRPCError.notRunning.errorDescription == "The Pi process is not running.")

    print("\n== Concurrent reads and writes under Swift 6 ==")
    let iterations = 400
    let ok = await withTaskGroup(of: Bool.self) { group in
        for i in 0..<8 {
            group.addTask {
                for j in 0..<iterations {
                    let choice: AppLanguage = ((i + j) % 3 == 0) ? .english : (((i + j) % 3 == 1) ? .simplifiedChinese : .system)
                    AppLocalization.setLanguage(choice)
                    let locale = AppLocalization.effectiveLocale
                    let text = L10n.string("Settings")
                    if locale.identifier.isEmpty || text.isEmpty { return false }
                }
                return true
            }
        }
        var allOK = true
        for await result in group {
            if !result { allOK = false }
        }
        return allOK
    }
    check("concurrent language switches and L10n reads succeed", ok)
    AppLocalization.setLanguage(.system)

    print(failures == 0 ? "\nRESULT: all checks passed" : "\nRESULT: \(failures) check(s) failed")
    return failures == 0 ? 0 : 1
}
