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
    check("AppLocalization updates immediately on language mutation (before persist)",
          AppLocalization.currentLanguage == .simplifiedChinese)
    store.persist()
    check("effectiveLocale is zh-Hans", store.effectiveLocale.identifier == "zh-Hans", store.effectiveLocale.identifier)
    check("UserDefaults persists picode.language", defaults.string(forKey: "picode.language") == "zh-Hans")
    check("AppleLanguages synced to [zh-Hans]",
          defaults.persistentDomain(forName: suiteName)?["AppleLanguages"] as? [String] == ["zh-Hans"])

    let reloaded = PreferencesStore(defaults: defaults)
    check("reloaded PreferencesStore restores simplifiedChinese", reloaded.language == .simplifiedChinese)

    reloaded.language = .english
    reloaded.persist()
    check("AppleLanguages synced to [en]",
          defaults.persistentDomain(forName: suiteName)?["AppleLanguages"] as? [String] == ["en"])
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

    let secondaryZh = AppLocalization.resolveSystemLocale(
        globalPreferredLanguages: ["ja-JP", "zh-Hans-CN"],
        fallback: Locale(identifier: "en")
    )
    check("resolves secondary supported language zh-Hans when primary is unsupported",
          secondaryZh.identifier.hasPrefix("zh-Hans"), secondaryZh.identifier)

    let secondaryEn = AppLocalization.resolveSystemLocale(
        globalPreferredLanguages: ["fr-FR", "en-GB"],
        fallback: Locale(identifier: "zh-Hans")
    )
    check("resolves secondary supported language en when primary is unsupported",
          secondaryEn.identifier.hasPrefix("en"), secondaryEn.identifier)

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
    check("HarnessDescriptor.localizedSupportNote is nil for built-in pi",
          piDescriptor.localizedSupportNote == nil)
    var customDescriptor = piDescriptor
    customDescriptor.id = HarnessID(rawValue: "custom-agent")
    customDescriptor.supportNote = "Custom adapter note."
    check("HarnessDescriptor.localizedSupportNote returns copy for custom descriptor",
          customDescriptor.localizedSupportNote == "Custom adapter note.",
          customDescriptor.localizedSupportNote ?? "nil")
    check("AgentRuntimeError.notRunning localized description",
          AgentRuntimeError.notRunning.errorDescription == "The agent process is not running.")
    check("PiRPCError.notRunning localized description",
          PiRPCError.notRunning.errorDescription == "The Pi process is not running.")

    print("\n== Compiled bundle lookup ==")
    if let bundleArgIndex = CommandLine.arguments.firstIndex(of: "--bundle"),
       bundleArgIndex + 1 < CommandLine.arguments.count {
        let bundlePath = CommandLine.arguments[bundleArgIndex + 1]
        let appBundle = Bundle(path: bundlePath)
        check("loaded Pie.app bundle at \(bundlePath)", appBundle != nil)
        if let appBundle {
            let en = Locale(identifier: "en")
            let zh = Locale(identifier: "zh-Hans")

            check("en General", L10n.string("General", locale: en, bundle: appBundle) == "General",
                  L10n.string("General", locale: en, bundle: appBundle))
            check("zh-Hans General", L10n.string("General", locale: zh, bundle: appBundle) == "常规",
                  L10n.string("General", locale: zh, bundle: appBundle))

            check("en New Session", L10n.string("New Session", locale: en, bundle: appBundle) == "New Session",
                  L10n.string("New Session", locale: en, bundle: appBundle))
            check("zh-Hans New Session", L10n.string("New Session", locale: zh, bundle: appBundle) == "新建会话",
                  L10n.string("New Session", locale: zh, bundle: appBundle))

            check("en Compact Context", L10n.string("Compact Context", locale: en, bundle: appBundle) == "Compact Context",
                  L10n.string("Compact Context", locale: en, bundle: appBundle))
            check("zh-Hans Compact Context", L10n.string("Compact Context", locale: zh, bundle: appBundle) == "压缩上下文",
                  L10n.string("Compact Context", locale: zh, bundle: appBundle))

            check("en Manage Harnesses…", L10n.string("Manage Harnesses…", locale: en, bundle: appBundle) == "Manage Harnesses…",
                  L10n.string("Manage Harnesses…", locale: en, bundle: appBundle))
            check("zh-Hans Manage Harnesses…", L10n.string("Manage Harnesses…", locale: zh, bundle: appBundle) == "管理 Harness…",
                  L10n.string("Manage Harnesses…", locale: zh, bundle: appBundle))

            check("en Appearance", L10n.string("Appearance", locale: en, bundle: appBundle) == "Appearance",
                  L10n.string("Appearance", locale: en, bundle: appBundle))
            check("zh-Hans Appearance", L10n.string("Appearance", locale: zh, bundle: appBundle) == "外观",
                  L10n.string("Appearance", locale: zh, bundle: appBundle))

            check("en Language", L10n.string("Language", locale: en, bundle: appBundle) == "Language",
                  L10n.string("Language", locale: en, bundle: appBundle))
            check("zh-Hans Language", L10n.string("Language", locale: zh, bundle: appBundle) == "语言",
                  L10n.string("Language", locale: zh, bundle: appBundle))

            check("en Rename", L10n.string("Rename", locale: en, bundle: appBundle) == "Rename",
                  L10n.string("Rename", locale: en, bundle: appBundle))
            check("zh-Hans Rename", L10n.string("Rename", locale: zh, bundle: appBundle) == "重命名",
                  L10n.string("Rename", locale: zh, bundle: appBundle))

            let count = 3
            check("zh-Hans interpolated Update all",
                  L10n.string("Update all (\(count))", locale: zh, bundle: appBundle) == "全部更新 (3)",
                  L10n.string("Update all (\(count))", locale: zh, bundle: appBundle))

            let delay = "5s"
            check("zh-Hans reordered positional specifiers",
                  L10n.string("Attempt \(1) of \(3) in \(delay)", locale: zh, bundle: appBundle) == "将在 5s 后进行第 1/3 次重试",
                  L10n.string("Attempt \(1) of \(3) in \(delay)", locale: zh, bundle: appBundle))

            check("en reordered positional specifiers",
                  L10n.string("Attempt \(1) of \(3) in \(delay)", locale: en, bundle: appBundle) == "Attempt 1 of 3 in 5s",
                  L10n.string("Attempt \(1) of \(3) in \(delay)", locale: en, bundle: appBundle))

            check("live toggle en -> zh-Hans -> en against compiled bundle",
                  L10n.string("Settings", locale: en, bundle: appBundle) == "Settings"
                    && L10n.string("Settings", locale: zh, bundle: appBundle) == "设置"
                    && L10n.string("Settings", locale: en, bundle: appBundle) == "Settings")

            let zhCompact = L10n.string(
                String.LocalizationValue(PaletteCommand.compactContext.englishTitle),
                locale: zh,
                bundle: appBundle
            )
            check("PaletteCommand Chinese lookup matches 压缩上下文 and bilingual search",
                  zhCompact == "压缩上下文" && zhCompact.contains("压缩")
                    && PaletteCommand.compactContext.matches(query: "compact"),
                  zhCompact)

            check("zh-Hans Format-backed strings resolve cleanly from compiled bundle",
                  L10n.string("now", locale: zh, bundle: appBundle) == "刚刚"
                    && L10n.string("Today", locale: zh, bundle: appBundle) == "今天"
                    && L10n.string("Yesterday", locale: zh, bundle: appBundle) == "昨天"
                    && L10n.string("1 line", locale: zh, bundle: appBundle) == "1 行"
                    && L10n.string("\("42") lines", locale: zh, bundle: appBundle) == "42 行")

            check("zh-Hans review-pass additions resolve cleanly from compiled bundle",
                  L10n.string("Show Pinned", locale: zh, bundle: appBundle) == "显示已置顶"
                    && L10n.string("Hide Projects", locale: zh, bundle: appBundle) == "隐藏项目"
                    && L10n.string("Compacted context", locale: zh, bundle: appBundle) == "已压缩上下文"
                    && L10n.string("Could not read \("demo.txt").", locale: zh, bundle: appBundle) == "无法读取 demo.txt。")
        }
    } else {
        print("  skip --bundle not provided (pass --bundle /path/to/Pie.app to verify compiled catalog)")
    }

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
