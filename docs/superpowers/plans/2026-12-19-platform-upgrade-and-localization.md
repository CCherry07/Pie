# PiCode Platform Upgrade (macOS 27 / Swift 6) & Localization Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Upgrade PiCode to `MACOSX_DEPLOYMENT_TARGET = 27.0` and `SWIFT_VERSION = 6.0` with zero compiler errors/warnings, then add full English (`en`) and Simplified Chinese (`zh-Hans`) localization via `Localizable.xcstrings` with live in-app language switching in General Settings.

**Architecture:** Stage 1 upgrades Xcode project settings and `Tools/SmokeTest/` scripts to macOS 27.0 + Swift 6 and resolves all strict-concurrency and macOS 26+ deprecation diagnostics in place without changing the existing service concurrency architecture. Stage 2 adds a thread-safe `AppLocalization` / `L10n` layer backed by `Synchronization.Mutex` and `LocalizedStringResource`, binds SwiftUI views via `.environment(\.locale, ...)` (never `.id()` on `RootView`), migrates shared UI components and app copy to localizable keys/resources, and populates `PiCode/Localizable.xcstrings` verified against Xcode's emitted `.stringsdata` and compiled `Localizable.loctable`.

**Tech Stack:** Swift 6.0 (Apple Swift 6.4.4), macOS 27.0 SDK (Xcode 27.3), SwiftUI, AppKit, Foundation (`LocalizedStringResource`, `Locale`), `Synchronization.Mutex`, Apple String Catalog (`Localizable.xcstrings`), zero external dependencies.

**Spec:** `docs/superpowers/specs/2026-12-19-platform-upgrade-and-localization-design.md`

## Global Constraints

- Minimum deployment target: `MACOSX_DEPLOYMENT_TARGET = 27.0` (Debug & Release); language mode: `SWIFT_VERSION = 6.0` (Debug & Release).
- Preserve user's local `DEVELOPMENT_TEAM = 86R6A58X39` and `knownRegions = (en, Base, "zh-Hans")` in `PiCode.xcodeproj/project.pbxproj`.
- Keep zero external SwiftPM dependencies.
- Keep `LOCALIZATION_PREFERS_STRING_CATALOGS = YES`, `SWIFT_EMIT_LOC_STRINGS = YES`, and `STRING_CATALOG_GENERATE_SYMBOLS = NO` so standalone `swiftc` scripts in `Tools/SmokeTest/` continue compiling without Xcode symbol codegen.
- Never apply `.id(language)` to `RootView` (must preserve `@State`, open sessions, sidebar/inspector geometry, and Settings sheet/tab position on live switch).
- Never translate harness outputs, model IDs, provider IDs, file paths, git branches, shortcuts (`⌘N`), or brand names (`Pi`, `Oh My Pi`, `Claude Code`, `Codex`, `OpenCode`, `Muse Code`, `DeepSeek Harness`, `Pie`, `PiCode`); retain English `Harness` in Chinese copy.
- Do not refactor historical in-memory `String` event/error state (`errorBanner`, `ActivityEntry`, existing `TranscriptItem` system/error rows) for retroactive re-translation; live UI, menus, command palette, settings, formatters, and newly emitted errors switch immediately.
- Update compiler flags on all 12 `Tools/SmokeTest/run*.sh` scripts; repair self-contained CLI scripts (`run-json.sh`, `run-title.sh`) plus new `run-localization.sh`, without rehabilitating upstream-broken environment-dependent or GUI smoke scripts.

## Review Focus

- Switching `en` → `zh-Hans` → restart → `.system` on a machine whose macOS system language is English: `AppLocalization` must resolve `NSGlobalDomain`'s `AppleLanguages` rather than getting stuck on the process-launch `AppleLanguages` override.
- Dynamic user/filesystem strings (project names, file paths, branch names, harness stdout, provider names) passed to `SettingsRow` / `SettingsSection` / `BannerView` / `StatusPill` / `Text`: must use `verbatim:` / `String` paths so arbitrary user text containing `%` or matching an English UI key is never misinterpreted as a localization key or format string.
- Format specifier mismatch between `en` source keys and `zh-Hans` translations (`%@`, `%lld`, `%1$@`, etc.) in `Localizable.xcstrings`: must be validated programmatically against Xcode's emitted `.stringsdata` so interpolated strings never crash or drop arguments at runtime.
- Command Palette search while in Simplified Chinese mode: typing either Chinese (`压缩`) or English (`compact`) must match the same command.
- Concurrent nonisolated calls (`LocalizedError.errorDescription`, `Format.*`) racing with `@MainActor` language switches: must compile cleanly under Swift 6 strict concurrency and pass concurrent read/write stress assertions.

---

### Task 1: Platform & Swift 6 Upgrade + Compiler Diagnostic Cleanup

**Files:**
- Modify: `PiCode.xcodeproj/project.pbxproj`
- Modify: `Tools/SmokeTest/run.sh`, `run-composer.sh`, `run-extension.sh`, `run-index.sh`, `run-json.sh`, `run-open.sh`, `run-paths.sh`, `run-providers.sh`, `run-replay.sh`, `run-sidebar-align.sh`, `run-sidebar-click.sh`, `run-title.sh`
- Modify: `PiCode/Shared/Text/RenderCache.swift`
- Modify: `PiCode/Shared/Text/Markdown.swift`
- Modify: `PiCode/Shared/Text/SyntaxHighlighter.swift`
- Modify: `PiCode/Features/Conversation/InlineCodeText.swift`
- Modify: `PiCode/Features/Conversation/MarkdownView.swift`
- Modify: `PiCode/Features/Conversation/ConversationMessageRow.swift`
- Modify: `PiCode/Features/Composer/ComposerTextView.swift`
- Modify: `PiCode/Features/Composer/ComposerView.swift`
- Modify: `PiCode/Features/Root/SetupViews.swift`
- Modify: `PiCode/Features/Sidebar/SidebarHeader.swift`
- Modify: `PiCode/Harness/HarnessInstallService.swift`
- Modify: `PiCode/Harness/HarnessDiscoveryService.swift`
- Modify: `PiCode/Harness/Adapters/ClaudeCodeRuntime.swift`, `CodexRuntime.swift`, `DeepSeekRuntime.swift`
- Modify: `PiCode/Models/RPCModels.swift`
- Modify: `PiCode/Services/PiDiscoveryService.swift`
- Modify: `PiCode/Services/PiProcess.swift`
- Modify: `PiCode/Services/SessionCatalogDatabase.swift`
- Modify: `PiCode/Services/WorkspaceLauncher.swift`
- Modify: `PiCode/Services/SessionIndex.swift`, `PiCode/Services/HarnessSessionIndex.swift` (if `ISO8601DateFormatter.piCode` signature changes)
- Modify: `PiCode/App/AppState.swift`
- Modify: `PiCode/App/DebugRenderBench.swift`

**Interfaces:**
- Produces: Clean Swift 6.0 / macOS 27.0 compilation baseline across Debug, Release, and self-contained CLI smoke tests (`run-json.sh`, `run-title.sh`).
- Produces: `RenderCache<Value: Sendable>: @unchecked Sendable` (and `@MainActor` cache for `SwiftUI.Text` in `InlineCodeText`), thread-safe `ISO8601DateFormatter.parsePiCode(_:) -> Date?` (or `PiCodeISO8601.parse(_:)`), `@MainActor` `WorkspaceLauncher.chooseDirectory` / `chooseSaveLocation`.

- [ ] **Step 1: Verify failing Swift 6 / macOS 27.0 baseline (RED)**

Run:
```bash
xcodebuild -project PiCode.xcodeproj -scheme PiCode -configuration Debug -destination 'platform=macOS' MACOSX_DEPLOYMENT_TARGET=27.0 SWIFT_VERSION=6.0 CODE_SIGNING_ALLOWED=NO build
```
Expected: FAIL with Swift 6 concurrency errors in `HarnessInstallService.swift`, `Markdown.swift`, etc.

- [ ] **Step 2: Upgrade `PiCode.xcodeproj/project.pbxproj` and all 12 `Tools/SmokeTest/run*.sh` scripts**

In `PiCode.xcodeproj/project.pbxproj`:
- Set `MACOSX_DEPLOYMENT_TARGET = 27.0;` in both Project Debug and Release configurations.
- Set `SWIFT_VERSION = 6.0;` in both Target Debug and Release configurations.
- Update `LastSwiftUpdateCheck = 2730;` and `LastUpgradeCheck = 2730;`.
- Keep `DEVELOPMENT_TEAM = 86R6A58X39;`, `knownRegions = (en, Base, "zh-Hans");`, `LOCALIZATION_PREFERS_STRING_CATALOGS = YES;`, `SWIFT_EMIT_LOC_STRINGS = YES;`.

In all 12 `Tools/SmokeTest/run*.sh` scripts:
- Update target to `-target "$(uname -m)-apple-macos27.0"` and `-swift-version 6`.
- In `Tools/SmokeTest/run-json.sh` and `Tools/SmokeTest/run-title.sh`, add `"$APP/Harness"` to `SOURCES=$(find ...)` so they resolve `HarnessID`/`AgentRuntime` types referenced by `Models` and `Services`.

- [ ] **Step 3: Fix concurrency and macOS 26+ deprecation diagnostics across the 18 Swift files**

Apply minimal, idiomatic Swift 6 fixes:
1. `RenderCache.swift`: constrain `final class RenderCache<Value: Sendable>: @unchecked Sendable` (or keep unconstrained `RenderCache<Value>` and add `extension RenderCache: @unchecked Sendable where Value: Sendable`, ensuring `MarkdownBlock` and `MarkdownInline` types conform to `Sendable`).
2. `InlineCodeText.swift`: isolate `roundedCodeCache` on `@MainActor` (since `SwiftUI.Text` is not `Sendable`) and replace all 3 `Text + Text` calls with `Text("\(result)\(Text(pending))")` / `Text("\(result)\(Text(content).customAttribute(InlineCodeTextAttribute()))")`. Also remove redundant `@available(macOS 15.0, *)` only if helpful or keep minimal diff.
3. `SetupViews.swift:69-71` & `SidebarHeader.swift:51-56`: replace `Text + Text` with SwiftUI `Text` interpolation (`let styledProject = Text(verbatim: projectName).underline(true, pattern: .dot, color: .secondary); return Text("What should we build in \(styledProject)?")` and `Text("\(nameText)  \(chevronText)")`).
4. `MarkdownView.swift`: make `PiCodeOpenFileAction`, `PiCodeOpenChangeAction`, `PiCodeOpenToolAction` `Sendable` (using `Sendable` identity enum/value and `@MainActor @Sendable` handler closures) so `static let disabled` and `EnvironmentKey.defaultValue` are concurrency-safe.
5. `ConversationMessageRow.swift`: mark `nonisolated static func ==` (or adjust Equatable conformance per Swift 6 View isolation).
6. `ComposerTextView.swift:103` & `ComposerView.swift:55-56`: mark `Coordinator` (or `currentModifiers`) and `ComposerMetrics` `@MainActor` so `NSApp.currentEvent` and `ComposerTextView.height(forLines:)` stay on the main actor cleanly.
7. `HarnessInstallService.swift`, `HarnessDiscoveryService.swift`, `PiDiscoveryService.swift`: use `Synchronization.Mutex<Data>` to hold `buffer` / `stdout` / `stderr` across concurrent closures instead of mutating captured `var`.
8. `PiProcess.swift`: type `var onEvent: (@Sendable (Event) -> Void)?` (and ensure caller closures in `PiRPCClient` etc. satisfy `@Sendable`).
9. `RPCModels.swift` (and callers in `SessionIndex.swift`, `HarnessSessionIndex.swift`): replace shared mutable `ISO8601DateFormatter.piCode` with a thread-safe helper `enum PiCodeISO8601 { static func date(from string: String) -> Date? }` using `Date.ISO8601FormatStyle` (with fractional seconds and fallback without fractional seconds), removing `extension ISO8601DateFormatter { static let piCode }`.
10. `WorkspaceLauncher.swift`: annotate `chooseDirectory` and `chooseSaveLocation` with `@MainActor`.
11. `DebugRenderBench.swift:179`: extract `RunLoop.main.run(mode: .default, before: Date())` into a synchronous `@MainActor private static func drainMainRunLoopOnce()` helper so it is not invoked directly from an `async` context.
12. `AppState.swift:358`, `SessionCatalogDatabase.swift:165`, `ClaudeCodeRuntime.swift:17`, `CodexRuntime.swift:16`, `DeepSeekRuntime.swift:21`: fix `nonisolated` / unused `database` check (`guard database != nil else { return }`) / explicit `@unchecked Sendable` conformances.

- [ ] **Step 4: Verify Debug build, Release build, and CLI smoke tests (GREEN)**

Run:
```bash
xcodebuild -project PiCode.xcodeproj -scheme PiCode -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO clean build
xcodebuild -project PiCode.xcodeproj -scheme PiCode -configuration Release -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
./Tools/SmokeTest/run-json.sh
./Tools/SmokeTest/run-title.sh
```
Expected: All commands exit 0 with **0 errors and 0 Swift compiler warnings** in `PiCode/` source files.

- [ ] **Step 5: Commit Stage 1**

```bash
git add PiCode.xcodeproj/project.pbxproj Tools/SmokeTest/ PiCode/
git commit -m "chore: upgrade deployment target to macOS 27.0 and Swift 6.0"
```

---

### Task 2: Localization Core Infrastructure (`AppLanguage`, `AppLocalization`, `L10n`), `PreferencesStore`, `Formatters`, and Settings Switcher

**Files:**
- Create: `PiCode/Shared/Utilities/Localization.swift`
- Create: `Tools/SmokeTest/LocalizationTest.swift`
- Create: `Tools/SmokeTest/run-localization.sh`
- Modify: `PiCode/Services/PreferencesStore.swift`
- Modify: `PiCode/Shared/Utilities/Formatters.swift`
- Modify: `PiCode/PiCodeApp.swift`
- Modify: `PiCode/Features/Settings/SettingsView.swift`

**Interfaces:**
- Consumes: Clean Swift 6 / macOS 27.0 toolchain from Task 1.
- Produces:
  - `enum AppLanguage: String, CaseIterable, Identifiable, Codable, Sendable { case system, english = "en", simplifiedChinese = "zh-Hans" }` with `var id: String`, `var localeIdentifier: String?`, `var displayName: String`.
  - `enum AppLocalization`:
    - `static var currentLanguage: AppLanguage { get }` (backed by `Synchronization.Mutex<AppLanguage>`)
    - `static var effectiveLocale: Locale { get }` (resolves `.english` → `Locale(identifier: "en")`, `.simplifiedChinese` → `Locale(identifier: "zh-Hans")`, `.system` → `resolveSystemLocale(globalPreferredLanguages:)`)
    - `static func resolveSystemLocale(globalPreferredLanguages: [String]?, fallback: Locale = .autoupdatingCurrent) -> Locale` (testable pure helper)
    - `static func setLanguage(_ language: AppLanguage)`
    - `static func apply(_ language: AppLanguage, to defaults: UserDefaults)` (updates mutex, `picode.language`, and `AppleLanguages`)
  - `enum L10n`:
    - `static func string(_ keyAndValue: String.LocalizationValue, table: String? = nil, bundle: Bundle = .main, comment: StaticString? = nil) -> String`
    - `static func string(_ resource: LocalizedStringResource) -> String`
    - `static func string(_ keyAndValue: String.LocalizationValue, locale: Locale, table: String? = nil, bundle: Bundle = .main) -> String`
  - `PreferencesStore.language: AppLanguage` and `PreferencesStore.effectiveLocale: Locale`.

- [ ] **Step 1: Write failing localization test (`Tools/SmokeTest/LocalizationTest.swift` + `Tools/SmokeTest/run-localization.sh`) (RED)**

Write `Tools/SmokeTest/LocalizationTest.swift` covering:
1. `AppLanguage` persistence in an isolated `UserDefaults(suiteName:)` and `AppleLanguages` sync (`["zh-Hans"]` for `.simplifiedChinese`, `["en"]` for `.english`, removed/`nil` for `.system`).
2. `AppLocalization.resolveSystemLocale(globalPreferredLanguages:fallback:)`: when global domain reports `["en-US", "zh-Hans-CN"]` even though fallback is `zh-Hans`, returns English locale; when global domain reports `["zh-Hans-CN", "en-US"]`, returns Simplified Chinese locale; when empty/`nil`, uses fallback.
3. `AppLanguage.displayName`: `.english.displayName == "English"`, `.simplifiedChinese.displayName == "简体中文"`, `.system.displayName` is non-empty (`"System"` in standalone fallback).
4. `L10n.string("Delete \(name)?")` interpolation returns `"Delete demo?"` in standalone CLI fallback.
5. Concurrent stress test: `DispatchQueue.concurrentPerform` reading `AppLocalization.effectiveLocale` and `L10n.string(...)` while switching languages across threads without crash/race.
6. `Format.relativeTime` / `Format.dayHeading` / `Format.lineCount` smoke checks using `AppLocalization.effectiveLocale`.

Make `Tools/SmokeTest/run-localization.sh` executable (`chmod +x`).

- [ ] **Step 2: Run `run-localization.sh` to verify it fails (RED)**

Run: `./Tools/SmokeTest/run-localization.sh`
Expected: FAIL with compile errors (`cannot find 'AppLanguage' in scope`, `cannot find 'AppLocalization' in scope`, `cannot find 'L10n' in scope`).

- [ ] **Step 3: Implement `Localization.swift`, update `PreferencesStore.swift`, `Formatters.swift`, `PiCodeApp.swift`, and `SettingsView.swift` (GREEN)**

1. Create `PiCode/Shared/Utilities/Localization.swift` implementing `AppLanguage`, `AppLocalization`, and `L10n` with `import Synchronization` (`Mutex<AppLanguage>`).
   - Ensure `resolveSystemLocale` reads `UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]` in `effectiveLocale` when `.system` is active.
2. Update `PiCode/Services/PreferencesStore.swift`:
   - Add `var language: AppLanguage` (with `Keys.language = "picode.language"`).
   - In `init(defaults:)`: load `language` (default `.system`), call `AppLocalization.setLanguage(language)`.
   - In `persist()` (and a `setLanguage(_:)` helper or `didSet` if clean): call `AppLocalization.apply(language, to: defaults)` so `AppleLanguages` and `AppLocalization` stay synced immediately.
   - Add `var effectiveLocale: Locale { _ = language; return AppLocalization.effectiveLocale }` so SwiftUI `@Observable` views reading `effectiveLocale` automatically invalidate when `language` changes.
   - Update `Appearance.label` and `SendKey.label` to use `L10n.string(...)`.
3. Update `PiCode/Shared/Utilities/Formatters.swift`:
   - Localize `"now"`, `"\(seconds)s ago"`, `"\(minutes)m ago"`, `"Yesterday"`, `"Today"`, `"Unknown"`, `"1 line"`, `"\(count.formatted()) lines"`, and pass `AppLocalization.effectiveLocale` to `.formatted(.dateTime...locale(...))` and `clockTime` formatting.
4. Update `PiCode/PiCodeApp.swift`:
   - Attach `.environment(\.locale, state.preferences.effectiveLocale)` to `RootView(state: state)` (DO NOT add `.id(...)`).
   - In `PiCodeCommands.body`: read `let _ = state.preferences.language` and localize `CommandMenu(L10n.string("Session"))` and `CommandMenu(L10n.string("Agent"))`.
5. Update `PiCode/Features/Settings/SettingsView.swift`:
   - In `GeneralSettings`, add a `Language` row inside the first section (`Appearance` or `General`) using `Dropdown` bound to `state.preferences.language` with `AppLanguage.allCases` and `label: { $0.displayName }`.

- [ ] **Step 4: Run tests and build to verify GREEN**

Run:
```bash
./Tools/SmokeTest/run-localization.sh
./Tools/SmokeTest/run-json.sh
./Tools/SmokeTest/run-title.sh
xcodebuild -project PiCode.xcodeproj -scheme PiCode -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
```
Expected: All 3 smoke tests PASS and Debug build succeeds with 0 errors and 0 warnings.

- [ ] **Step 5: Commit Task 2**

```bash
git add PiCode/Shared/Utilities/Localization.swift PiCode/Services/PreferencesStore.swift PiCode/Shared/Utilities/Formatters.swift PiCode/PiCodeApp.swift PiCode/Features/Settings/SettingsView.swift Tools/SmokeTest/LocalizationTest.swift Tools/SmokeTest/run-localization.sh
git commit -m "feat: add live localization infrastructure and language preference"
```

---

### Task 3: Localize Shared UI Components, App Chrome, Command Palette, Sidebar, Root, Packages, and Extension Views

**Files:**
- Modify: `PiCode/Features/Settings/SettingsComponents.swift`
- Modify: `PiCode/Features/Shared/UIComponents.swift`
- Modify: `PiCode/App/PaletteCommand.swift`
- Modify: `PiCode/App/AppState.swift`
- Modify: `PiCode/Features/Palette/CommandPaletteView.swift`, `PiCode/Features/Palette/Sheets.swift`
- Modify: `PiCode/Features/Root/AppRail.swift`, `RootView.swift`, `SessionHeaderMenu.swift`, `NewProjectSheet.swift`, `SetupViews.swift`
- Modify: `PiCode/Features/Sidebar/SidebarHeader.swift`, `SidebarRowMenus.swift`, `SidebarView.swift`
- Modify: `PiCode/Features/Packages/PackagesModel.swift`, `PackagesView.swift`
- Modify: `PiCode/Features/Extension/ExtensionChrome.swift`, `ExtensionDialogHost.swift`
- Modify: `Tools/SmokeTest/LocalizationTest.swift`, `Tools/SmokeTest/run-localization.sh`

**Interfaces:**
- Consumes: `L10n`, `AppLocalization`, `AppLanguage`, `PreferencesStore.effectiveLocale` from Task 2.
- Produces:
  - `SettingsSection`, `SettingsLabel`, `SettingsRow` accepting `LocalizedStringKey` (with `verbatim:` String overloads for dynamic values like file paths, model names, harness versions).
  - `BannerView`, `StatusPill`, `CopyButton` accepting `LocalizedStringKey` and `verbatim:` overloads.
  - `PaletteCommand.englishTitle: String`, `PaletteCommand.title: String` (localized via `L10n`), `PaletteCommand.matches(query: String) -> Bool` (matches localized title/group OR English title/group).

- [ ] **Step 1: Add failing test for `PaletteCommand` bilingual search matching in `Tools/SmokeTest/LocalizationTest.swift` (RED)**

Add test cases verifying `PaletteCommand.compactContext.matches(query: "compact")` is `true`, `PaletteCommand.matches(query:)` handles case-insensitive whitespace-trimmed queries against both localized and English titles/groups, and add `PiCode/App/PaletteCommand.swift` to `run-localization.sh` sources.

- [ ] **Step 2: Run `run-localization.sh` to verify RED**

Run: `./Tools/SmokeTest/run-localization.sh`
Expected: FAIL (`value of type 'PaletteCommand' has no member 'matches'`).

- [ ] **Step 3: Update shared components and localize App / Root / Sidebar / Palette / Packages / Extension modules (GREEN)**

1. `SettingsComponents.swift` & `UIComponents.swift`: add `LocalizedStringKey` initializers and explicit `verbatim:` String overloads (`SettingsSection`, `SettingsLabel`, `SettingsRow`, `BannerView`, `StatusPill`, `CopyButton`) so literal UI copy auto-localizes via `@Environment(\.locale)` and dynamic strings (paths, command output, error details) never get misread as keys.
2. `PaletteCommand.swift`: add `englishTitle`, `Group.englishLabel`, localize `title` and `Group.label` via `L10n.string(...)`, and add `func matches(query: String) -> Bool`. Update `CommandPaletteView.swift` to use `command.matches(query:)`.
3. Audit every user-facing string in `AppState.swift`, `Features/Root/*`, `Features/Sidebar/*`, `Features/Palette/*`, `Features/Packages/*`, `Features/Extension/*`:
   - SwiftUI views: use `Text("...")`, `Button("...")`, `Label("...", huge: ...)`, `.help("...")`, `.accessibilityLabel("...")` for UI copy; use `Text(verbatim: ...)` for project names, file paths, session titles, harness display names, command strings.
   - Non-SwiftUI `String` properties/methods/toasts/errors in `AppState`, `PackagesModel`, etc.: wrap with `L10n.string(...)`.
   - Ensure `Menu` / `Button` labels reading `L10n.string(...)` sit in views that observe `state.preferences.language` or `@Environment(\.locale)`.

- [ ] **Step 4: Run tests and Debug build to verify GREEN**

Run:
```bash
./Tools/SmokeTest/run-localization.sh
./Tools/SmokeTest/run-json.sh
./Tools/SmokeTest/run-title.sh
xcodebuild -project PiCode.xcodeproj -scheme PiCode -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
```
Expected: All smoke tests PASS, Debug build succeeds with 0 errors and 0 warnings.

- [ ] **Step 5: Commit Task 3**

```bash
git add PiCode/ Tools/SmokeTest/LocalizationTest.swift Tools/SmokeTest/run-localization.sh
git commit -m "feat: localize shared components, chrome, sidebar, palette, and root views"
```

---

### Task 4: Localize Session, Conversation, Composer, Inspector, Settings, Harness Descriptors, and Error Types

**Files:**
- Modify: `PiCode/Features/Session/PiSessionController.swift`, `SessionView.swift`, `TerminalPanel.swift`, `TranscriptBuilder.swift`, `TranscriptExporter.swift`
- Modify: `PiCode/Features/Conversation/ActionContent.swift`, `ConversationMessageRow.swift`, `ConversationRowsView.swift`, `ConversationView.swift`, `MarkdownBlockView.swift`, `MarkdownView.swift`, `ToolCallCard.swift`, `ToolCallContent.swift`, `ToolGroupView.swift`, `TranscriptRowView.swift`, `TranscriptRows.swift`, `UserMessageEditor.swift`
- Modify: `PiCode/Features/Composer/ComposerContextStrip.swift`, `ComposerModelPicker.swift`, `ComposerModelPickerSupport.swift`, `ComposerReasoningSlider.swift`, `ComposerTextView.swift`, `ComposerView.swift`, `ContextPickerPopover.swift`, `TrustViews.swift`
- Modify: `PiCode/Features/Inspector/InspectorArtifactRendering.swift`, `InspectorArtifactTypes.swift`, `InspectorPanes.swift`, `InspectorView.swift`
- Modify: `PiCode/Features/Settings/SettingsView.swift`, `HarnessesSettingsView.swift`, `ProvidersSettingsView.swift`, `HarnessAPISettingsView.swift`, `LocalHarnessAccountSettingsView.swift`
- Modify: `PiCode/Harness/HarnessDescriptor.swift`, `AgentRuntime.swift`, `HarnessInstallService.swift`, `LocalHarnessAccountService.swift`, `LocalHarnessAccountTypes.swift`
- Modify: `PiCode/Models/ProviderDiscoveryTypes.swift`, `JSONScanner.swift`, `Project.swift`, `TranscriptItem.swift`
- Modify: `PiCode/Services/PiRPCClient.swift`, `AppUpdater.swift`, `PiPackageService.swift`, `PiProviderService.swift`, `RPCFrameDecoder.swift`, `WorkspaceLauncher.swift`, `ProjectTrustService.swift`

**Interfaces:**
- Consumes: `L10n`, `AppLocalization`, and localized shared UI components from Tasks 2–3.
- Produces: Complete string extraction readiness across all remaining features, settings tabs, harness descriptions, and `LocalizedError` messages.

- [ ] **Step 1: Add failing test for `LocalizedError` & `HarnessDescriptor` localization in `Tools/SmokeTest/LocalizationTest.swift` (RED)**

Add assertions checking that `AgentRuntimeError.notRunning.errorDescription`, `PiRPCError.notRunning.errorDescription`, and `HarnessDescriptor.descriptor(for: .pi).localizedTagline` (computed dynamically via `L10n`, not frozen in a static `let` string!) return expected non-empty copy and recompute dynamically when language changes.

- [ ] **Step 2: Run `run-localization.sh` to verify RED**

Run: `./Tools/SmokeTest/run-localization.sh`
Expected: FAIL (`value of type 'HarnessDescriptor' has no member 'localizedTagline'`).

- [ ] **Step 3: Localize Session, Conversation, Composer, Inspector, Settings, Harness, Models, and Services (GREEN)**

1. `HarnessDescriptor.swift`: keep `tagline: String` / `supportNote: String?` or expose computed `localizedTagline: String` / `localizedSupportNote: String?` backed by `L10n.string(...)` so static `HarnessDescriptor.all` never caches a stale launch-time translation! Update `HarnessesSettingsView` / `NewProjectSheet` to display `localizedTagline` / `localizedSupportNote`.
2. Localize all 9 `LocalizedError` types (`AgentRuntimeError`, `PiRPCError`, `ProviderDiscoveryError`, `JSONScanner.ParseError`, `AppUpdater.UpdateError`, `PiPackageService.PackageError`, `PiProviderService.CredentialError`, `RPCFrameDecoderError`) and `WorkspaceLauncher.chooseDirectory` prompt/message via `L10n.string(...)`.
3. Localize all remaining views in `Features/Session/`, `Features/Conversation/`, `Features/Composer/`, `Features/Inspector/`, `Features/Settings/`:
   - Pay special attention to `ToolGroupView` / `TranscriptRows` (`Worked for ...`, `Thinking`, `Run command`, `Edited file`, `Read file`, `Failed`, etc.), `ComposerModelPicker`, `ComposerReasoningSlider`, `TrustViews`, `InspectorPanes`, `HarnessesSettingsView`, `ProvidersSettingsView`, `HarnessAPISettingsView`, `LocalHarnessAccountSettingsView`, and `SettingsView` (`SettingsTab.title`, `SettingsTab.Group.title`, all 6 tabs).
   - Ensure dynamic code/logs/paths/provider names/model names use `Text(verbatim:)` or `verbatim:` component overloads.
   - Ensure `Dropdown` labels and any computed `String` properties inside views call `L10n.string(...)` dynamically.

- [ ] **Step 4: Run tests and Debug build to verify GREEN**

Run:
```bash
./Tools/SmokeTest/run-localization.sh
./Tools/SmokeTest/run-json.sh
./Tools/SmokeTest/run-title.sh
xcodebuild -project PiCode.xcodeproj -scheme PiCode -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
```
Expected: All smoke tests PASS, Debug build succeeds with 0 errors and 0 warnings.

- [ ] **Step 5: Commit Task 4**

```bash
git add PiCode/ Tools/SmokeTest/LocalizationTest.swift
git commit -m "feat: localize session, conversation, composer, inspector, settings, and errors"
```

---

### Task 5: Populate Complete `PiCode/Localizable.xcstrings` (`en` + `zh-Hans`), Validate 100% Coverage, and Verify Compiled Bundle Runtime Localization

**Files:**
- Create: `PiCode/Localizable.xcstrings`
- Create: `Tools/SmokeTest/verify-localization.py`
- Modify: `Tools/SmokeTest/LocalizationTest.swift`
- Modify: `Tools/SmokeTest/run-localization.sh`

**Interfaces:**
- Consumes: Emitted `.stringsdata` files from Xcode build (`SWIFT_EMIT_LOC_STRINGS = YES`) covering Tasks 2–4, plus `L10n` / `AppLocalization` from Task 2.
- Produces: Complete `PiCode/Localizable.xcstrings` (`en` + `zh-Hans`), compiled `Pie.app/Contents/Resources/Localizable.loctable`, automated validation script `Tools/SmokeTest/verify-localization.py`, and bundle-backed runtime localization test proving live `en` ↔ `zh-Hans` lookup against the built `.app` bundle.

- [ ] **Step 1: Write `Tools/SmokeTest/verify-localization.py` and run it before `Localizable.xcstrings` exists (RED)**

Write `Tools/SmokeTest/verify-localization.py` to check:
1. `PiCode/Localizable.xcstrings` exists and parses as valid JSON with `sourceLanguage == "en"`.
2. Collects every key from all `.stringsdata` files in the build's DerivedData directory (`--stringsdata-dir`).
3. Every extracted key exists in `Localizable.xcstrings`.
4. Every entry without `"shouldTranslate": false` has a `localizations["zh-Hans"].stringUnit` with `state == "translated"` and non-empty `value`.
5. Format specifier validation: extracts format specifiers (`%@`, `%lld`, `%lf`, `%1$@`, etc.) from each key and verifies `zh-Hans` preserves the exact multiset of specifiers (accounting for positional reordering like `%2$@` / `%1$@`).
6. No leftover English `"Harness"` mistranslation drift (sanity check against spec glossary where applicable).

Run `python3 Tools/SmokeTest/verify-localization.py` → Expected: FAIL (`PiCode/Localizable.xcstrings not found`).

- [ ] **Step 2: Extract all keys from Debug build `.stringsdata` and author complete `PiCode/Localizable.xcstrings`**

1. Build Debug with `xcodebuild` (which emits `.stringsdata` files into DerivedData).
2. Extract the complete sorted key catalog (including comments and source file locations) from the emitted `.stringsdata` files.
3. Author complete, natural, idiomatic Simplified Chinese (`zh-Hans`) translations for every translatable key in `PiCode/Localizable.xcstrings`, following the spec glossary (`Harness` kept in English; `Session` → `会话`; `Chat` → `对话`; `Project` → `项目`; `Inspector` → `检查器`; `Sidebar` → `侧边栏`; `Composer` → `输入框`; `Provider` → `服务商`; `Thinking level` → `思考深度`; `Compact context` → `压缩上下文`; `Fork` → `分叉`; `Clone` → `克隆`; `Steer` → `中途引导`; `Follow-up` → `排队追问`; `Prompt` → `提示词`). Mark pure symbols/punctuation/empty strings/verbatim tokens as `"shouldTranslate": false`.

- [ ] **Step 3: Add runtime `.loctable` bundle verification to `LocalizationTest.swift` and run full verification suite (GREEN)**

Extend `Tools/SmokeTest/LocalizationTest.swift` to accept an optional `--bundle <path-to-Pie.app>` argument: when provided, load `Bundle(path:)` and verify real runtime `L10n.string(..., bundle: appBundle)` lookup returns:
- English `"General"`, `"New Session"`, `"Compact Context"`, `"Manage Harnesses…"` when `AppLocalization.setLanguage(.english)`
- Simplified Chinese `"常规"`, `"新建会话"`, `"压缩上下文"`, `"管理 Harness…"` when `AppLocalization.setLanguage(.simplifiedChinese)`
- Live flipping back to English and back to `.system` in the same process without restarting!

Run full verification:
```bash
xcodebuild -project PiCode.xcodeproj -scheme PiCode -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO clean build
xcodebuild -project PiCode.xcodeproj -scheme PiCode -configuration Release -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
python3 Tools/SmokeTest/verify-localization.py --stringsdata-dir <DerivedData-Intermediates-dir>
./Tools/SmokeTest/run-json.sh
./Tools/SmokeTest/run-title.sh
./Tools/SmokeTest/run-localization.sh --bundle <Built-Pie.app-path>
```
Expected:
- Debug and Release builds succeed with **0 errors, 0 Swift warnings**;
- `Pie.app/Contents/Resources/Localizable.loctable` exists;
- `verify-localization.py` reports **0 missing keys, 0 untranslated keys, 0 format specifier mismatches**;
- All 3 smoke tests including real compiled `.app` bundle bilingual lookup PASS.

- [ ] **Step 4: Commit Task 5**

```bash
git add PiCode/Localizable.xcstrings Tools/SmokeTest/verify-localization.py Tools/SmokeTest/LocalizationTest.swift Tools/SmokeTest/run-localization.sh
git commit -m "feat: add complete English and Simplified Chinese String Catalog and localization verification"
```
