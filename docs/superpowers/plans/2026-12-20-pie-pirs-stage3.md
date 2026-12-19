# Pie（PiCode）阶段 3 实施计划：macOS 27 Liquid Glass 原生重构、菜单栏常驻与全局快捷键

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将 `Pie`（`PiCode`）升级为纯正 macOS 27 Liquid Glass 原生桌面壳层（单实例 `Window` + `NavigationSplitView` + 原生 `.toolbar` 胶囊 + 原生 `.inspector` + 悬浮液态玻璃控制层 + 独立可缩放 `Settings` 窗口），并新增纯原生 `MenuBarExtra` 菜单栏常驻与基于 `sindresorhus/KeyboardShortcuts` 的全局快捷键。

**Architecture:** 先在零第三方依赖层建立纯模型、无障碍玻璃修饰器与单通道窗口路由（`MenuBarSummary`、`LiquidGlass.swift`、`AppSceneRouter`），随后将主窗口外壳切至原生 `NavigationSplitView` + `.toolbar` + `.inspector` 并以 `SidebarFooterBar` 替代 `AppRail`；接着升级所有悬浮控制层的 Liquid Glass 与 Reduce Transparency 回退；再依次接入纯原生 `MenuBarExtra`、隔离于 `Features/Shortcuts/` 的 `KeyboardShortcuts` 3.1.0+、重构独立 macOS 27 `Settings` 窗口，最后补齐双语本地化与全量验证守卫。

**Tech Stack:** Swift 6.0、SwiftUI & AppKit（`MacOSX27.3.sdk` / `MACOSX_DEPLOYMENT_TARGET = 27.0`）、`STTextView` 2.4.1、`Textual` 0.5.0、`CodeEditSourceEditor` 0.15.2、`SwiftTerm` 1.21.0、新增唯一 SPM 依赖 `sindresorhus/KeyboardShortcuts`（`upToNextMajorVersion: 3.1.0`）。

**Spec:** [docs/superpowers/specs/2026-12-20-pie-pirs-stage3-design.md](../specs/2026-12-20-pie-pirs-stage3-design.md)

## Global Constraints

- 部署目标与工具链：`MACOSX_DEPLOYMENT_TARGET = 27.0`、`SWIFT_VERSION = 6.0`、Xcode 27.3、`DEVELOPMENT_TEAM = 86R6A58X39`；所有命令行 `xcodebuild` 调用必须加 `-skipPackagePluginValidation`。
- `PiCode.xcodeproj` 使用 `PBXFileSystemSynchronizedRootGroup`，新建源码文件放入 `PiCode/` 即自动入主 target，新建测试文件放入 `PiCodeTests/` 即自动入测试 target。
- SPM 严格隔离边界：`PiCode/{Models,Harness,Services,Shared}/` 与 `PiCode/App/AppState.swift` 保持**零第三方 SPM 依赖**；`import KeyboardShortcuts` 仅允许出现在 `PiCode/Features/Shortcuts/` 与 `PiCode/PiCodeApp.swift`。
- 唯一新增第三方依赖：`https://github.com/sindresorhus/KeyboardShortcuts`（`upToNextMajorVersion: 3.1.0`，Swift 6 原生，API 使用 `initial:` 而非旧版 `default:`）；禁止引入 `MenuBarExtraAccess`、`Luminare`、`SwiftUIIntrospect`。
- 材质分层铁律：Liquid Glass 仅用于导航层与悬浮控制层，**严禁**对 Transcript 正文、`CodeEditSourceEditor`、`DiffReviewView` 代码行、`SwiftTerm` 终端面板、`ChangesPane` / `ContextPane` / `PackagesView` 内容区使用玻璃或半透明底色；所有自定义玻璃浮层均须响应 `accessibilityReduceTransparency` / `NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency` 回退至高对比实体表面，且严禁双重材质叠加。
- 全局快捷键默认不预绑定（`initial: nil`）；`MenuBarExtra` 默认开启（`showMenuBarExtra = true`）且保持标准 `.regular` Dock 应用形态。
- 单元测试守卫：`PiCodeApp.isRunningUnitTests` 为 `true` 时不初始化 `AppState`、不插入 `MenuBarExtra`、不注册全局热键。
- 双语覆盖：全部新增/变更用户可见文案必须在 `PiCode/Localizable.xcstrings` 提供 `en` 与 `zh-Hans`，通过 `python3 Tools/SmokeTest/verify-localization.py` 与 `Tools/SmokeTest/run-localization.sh`。

## Review Focus

- **主窗关闭后从菜单栏 / 全局快捷键 / 系统通知唤起并聚焦：** 主窗被 `⌘W` 关闭后，点击 `MenuBarExtra` 会话、点击系统通知或按 `quickNewChat` 热键时，必须重建且仅重建一个主窗、精准跳转会话，并在 `RootView` 挂载后可靠消费 `pendingComposerFocus` 让光标落入输入框（pinned in Task 1 & Task 4 & Task 5）。
- **`MenuBarSummary` 去重与高优注意力保护：** 当同一会话既存在于活跃 `controllers` 又存在于 `projects` 索引，或处于内存 ephemeral 态时，不得重复渲染行，必须采用活跃 controller 的实时注意力/运行状态，且任何 `.needsInput` / `.failed` / `.unreadDone` 或运行中会话都不应被 `maxTotalItems = 6` 截断丢失（pinned in Task 1 & Task 4）。
- **Packages 暂隐 Inspector 与 Split Diff 窄窗折叠协同：** 打开 `Packages` 时 `.inspector` 暂隐但不清空 `state.isInspectorVisible`；离开 `Packages` 后恢复；窄窗下切 `Split Diff` 时自动收起侧边栏（`isSidebarVisible = false` ↔ `columnVisibility = .detailOnly`）并拓宽 inspector 到 `560pt`，事后用户仍可自由拖窄到 `300pt`，窗口过窄（`< 880pt`）时安全回退 Unified（pinned in Task 1 & Task 2）。
- **运行期动态切换「减少透明度」无双层材质残留：** 无论 SwiftUI 浮层还是 AppKit `ComposerCompletionPanelController`（`NSGlassEffectView`），在系统动态切换 Reduce Transparency 时都应平滑在单层玻璃与高对比实体之间切换，不残留双边框/双材质且不破坏补全浮窗自然高度测量（pinned in Task 3）。
- **非 `.ready` 启动阶段触发全局热键 / 菜单栏新建对话，以及 `XCTest` 隔离：** 当 `state.phase` 为 `.starting` 或 `.needsPi` 时，触发 `quickNewChat` 或菜单栏 `New Chat` 仅唤起主窗展示加载/安装指引而不强行创建坏会话；单元测试运行期间不触发任何 `MenuBarExtra` 或 Carbon 热键注册（pinned in Task 4 & Task 5）。

---

## File Structure

- **Create:**
  - `PiCode/Models/MenuBarSummary.swift` — 零依赖菜单栏会话汇总模型、分组优先级排序、去重截断与图标徽标投影
  - `PiCode/Shared/UI/LiquidGlass.swift` — 零依赖 SwiftUI 液态玻璃表面修饰器（自动处理 `accessibilityReduceTransparency` 实体回退）
  - `PiCode/App/AppSceneRouter.swift` — 单实例 `MainWindowScene` / `SettingsWindowScene` 标识常量与基于 `OpenWindowAction` 的窗口唤起/显隐/设置路由桥
  - `PiCode/Features/Sidebar/SidebarFooterBar.swift` — 替代 `AppRail` 的侧边栏底部紧凑栏（Packages、More 6 项菜单、迁移过来的 `UpdateButton`、Settings）
  - `PiCode/Features/MenuBar/MenuBarPopoverView.swift` — 纯原生 `MenuBarExtra` 窗口式弹层（320pt，Needs Attention / Running / Recent + 底部快捷动作）
  - `PiCode/Features/Shortcuts/GlobalShortcutsManager.swift` — 隔离 `import KeyboardShortcuts`，声明 `.toggleMainWindow` / `.quickNewChat`（`initial: nil`）并处理触发路由
  - `PiCode/Features/Shortcuts/ShortcutsSettingsView.swift` — Settings → `Shortcuts` 标签页（全局热键 `Recorder` + 由 `PaletteCommand` 派生的应用内快捷键速查表）
  - `Tools/SmokeTest/Stage3CoreTest.swift` & `Tools/SmokeTest/run-stage3-core.sh` — 阶段 3 零依赖核心单元测试 + 架构隔离与无障碍/反玻璃静态守卫
  - `PiCodeTests/Stage3Tests.swift` — 宿主 XCTest（`AppSceneRouter`、`AppState` 菜单栏/Packages/Split Diff/聚焦衔接、热键非 `.ready` 守卫）
- **Modify:**
  - `PiCode/Services/PreferencesStore.swift` — 新增 `showMenuBarExtra: Bool`（默认 `true`）持久化
  - `PiCode/App/AppState.swift` — 挂载 `sceneRouter`、`inspectorPreferredWidth`、`splitDiffExpandRevision`、`pendingComposerFocus`、`packagesRefreshTick`、`menuBarSummary`；移除 `isSettingsPresented`；更新 `openSettings(tab:)`、`maxInspectorWidth`、`requestSplitDiffRoom`
  - `PiCode/App/PreviewSupport.swift` — 移除旧 `isSettingsPresented` 参数
  - `PiCode/PiCodeApp.swift` — `WindowGroup` → 单实例主窗 `Window` + 独立设置 `Window` + `MenuBarExtra(isInserted:)` + 单元测试守卫的 `GlobalShortcutsManager`；通知点击改走 `sceneRouter.showMainWindow()`
  - `PiCode/Features/Root/RootView.swift` — 切换为 `NavigationSplitView` + 原生 `.toolbar` 双胶囊 + `.navigationTitle`/`.navigationSubtitle` + `.inspector(isPresented:)` + Toast Liquid Glass
  - `PiCode/Features/Root/SessionHeaderMenu.swift` — 适配原生 `.toolbar` 按钮标签尺寸
  - `PiCode/Shared/UI/AppTheme.swift` — 移除 `WindowVibrancy`、`TitlebarDragArea`、`TitlebarDragNSView`、`SidebarColumnBackground` 及废弃 chrome/sidebar 透明色
  - `PiCode/Features/Sidebar/SidebarView.swift` & `PiCode/Features/Sidebar/SidebarHeader.swift` — 移除自绘列背景，挂载 `SidebarFooterBar`（`.safeAreaInset(edge: .bottom)`），清理旧 hiddenTitleBar 偏移注释
  - `PiCode/Features/Packages/PackagesView.swift` — 移除重复顶部 `header` 条，响应 `packagesRefreshTick`
  - `PiCode/Features/Composer/ComposerView.swift` — 方案 A 分离式双层玻璃条（`GlassEffectContainer(spacing: 8)` + `6pt` 间距，去 `-18pt` 压叠）+ `composerBox` Liquid Glass + `ComposerSuggestionList(drawsBackground:)`
  - `PiCode/Features/Composer/ComposerCompletionPanelController.swift` — AppKit `NSGlassEffectView` + `accessibilityDisplayShouldReduceTransparency` 实体回退与实时监听
  - `PiCode/Features/Session/SessionView.swift` — 分模式轻量底部柔化渐变（保留 `.overlay { composerLayer }` 与居中落地动画）
  - `PiCode/Features/Conversation/ConversationView.swift` — Jump-to-Latest 胶囊升级为 `.piGlassSurface`
  - `PiCode/Features/Inspector/DiffReviewView.swift` — `commentPoolBar` 迁至原生 `.safeAreaBar(edge: .bottom)` + `.scrollEdgeEffectStyle(.soft, for: .bottom)` + `.piGlassSurface`
  - `PiCode/Features/Settings/SettingsView.swift` & `PiCode/Features/Settings/SettingsComponents.swift` — 原生 `NavigationSplitView` 浮玻璃侧栏 + 独立窗口工具栏 + `General → Menu Bar` 开关 + `Shortcuts` 标签页
  - `PiCode.xcodeproj/project.pbxproj` — 添加 `sindresorhus/KeyboardShortcuts`（`upToNextMajorVersion: 3.1.0`）
  - `PiCode/Localizable.xcstrings` — 补全所有阶段 3 `en` + `zh-Hans` 译文
  - `Tools/SmokeTest/run-sidebar-align.sh` & `Tools/SmokeTest/SidebarAlignTest.swift` — 移除废弃 hiddenTitleBar 像素检测，保留并强化侧边栏核心对齐/节律/字重/注意力/Footer 断言
  - `PiCodeTests/ComposerTests.swift` — 增加补全浮窗 Reduce Transparency 切换回归测试
- **Delete:**
  - `PiCode/Features/Root/AppRail.swift`

---

### Task 1: Zero-Dependency Stage 3 Foundations (`MenuBarSummary`, `PreferencesStore.showMenuBarExtra`, `LiquidGlass`, `AppSceneRouter`) & Core Harness

**Files:**
- Create: `PiCode/Models/MenuBarSummary.swift`
- Create: `PiCode/Shared/UI/LiquidGlass.swift`
- Create: `PiCode/App/AppSceneRouter.swift`
- Modify: `PiCode/Services/PreferencesStore.swift:52-267`
- Modify: `PiCode/App/AppState.swift:57-260`
- Create: `Tools/SmokeTest/Stage3CoreTest.swift`
- Create: `Tools/SmokeTest/run-stage3-core.sh`

**Interfaces:**
- Consumes: `SessionAttention` (`PiCode/Models/Project.swift`), `AppTheme` (`PiCode/Shared/UI/AppTheme.swift`), `PreferencesStore` (`PiCode/Services/PreferencesStore.swift`).
- Produces:
  - `struct MenuBarSessionItem: Identifiable, Equatable, Sendable` (`id: String { controllerKey }`, `controllerKey: String`, `title: String`, `projectName: String`, `attention: SessionAttention`, `isRunning: Bool`, `updatedAt: Date`, `isEphemeral: Bool`)
  - `struct MenuBarSummary: Equatable, Sendable` (`attentionItems: [MenuBarSessionItem]`, `runningItems: [MenuBarSessionItem]`, `recentItems: [MenuBarSessionItem]`, `attentionCount: Int`, `runningCount: Int`, `isEmpty: Bool`, `badgeText: String?`, `static func build(from items: [MenuBarSessionItem], maxTotalItems: Int = 6) -> MenuBarSummary`)
  - `extension View { func piGlassSurface<S: Shape>(in shape: S, interactive: Bool = false, tint: Color? = nil, fallbackFill: Color, fallbackStroke: Color? = AppTheme.cardStroke, fallbackShadow: Color? = nil) -> some View }`
  - `enum MainWindowScene { static let id = "main" }` & `enum SettingsWindowScene { static let id = "settings" }`
  - `@MainActor final class AppSceneRouter` (`registerOpenWindow(_ action: OpenWindowAction)`, `showMainWindow()`, `toggleMainWindow()`, `openSettings()`, `var isMainWindowVisible: Bool`)
  - `PreferencesStore.showMenuBarExtra: Bool`（default `true`, UserDefaults key `"showMenuBarExtra"`）
  - `AppState`: `let sceneRouter = AppSceneRouter()`, `var inspectorPreferredWidth: CGFloat = 420`, `private(set) var splitDiffExpandRevision = 0`, `var pendingComposerFocus = false`, `private(set) var packagesRefreshTick = 0`, `func requestPackagesRefresh()`, `func requestComposerFocus()`, `func consumePendingComposerFocus() -> Bool`, `var menuBarSummary: MenuBarSummary`

- [ ] **Step 1: Write the failing Stage 3 core smoke test (`Stage3CoreTest.swift` & `run-stage3-core.sh`)**

Create `Tools/SmokeTest/Stage3CoreTest.swift` testing:
1. `MenuBarSummary.build(from:maxTotalItems: 6)`:
   - Priority ordering in `attentionItems`: `.needsInput` > `.failed` > `.unreadDone`, ties broken by `updatedAt` descending.
   - An item with both `isRunning == true` and `attention == .needsInput` appears ONLY in `attentionItems` (not duplicated in `runningItems`).
   - Duplicate `controllerKey` inputs merge cleanly keeping the higher-urgency / live item (`attention`, `isRunning`, latest `updatedAt`).
   - All `attentionItems` and `runningItems` are preserved even when their combined count exceeds `maxTotalItems = 6` (and `recentItems` is then `[]`).
   - When `attentionItems.count + runningItems.count < 6`, `recentItems` fills only the remaining slots up to `6`, sorted by `updatedAt` descending, excluding keys already in attention/running.
   - `badgeText`: returns `"\(attentionCount)"` when `attentionCount > 0`, `nil` when idle (and `runningCount` tracked accurately).
2. `PreferencesStore(defaults:)`:
   - Fresh `UserDefaults` defaults `showMenuBarExtra == true`.
   - Setting `showMenuBarExtra = false`, calling `persist()`, and reloading a second `PreferencesStore(defaults:)` restores `false`.
3. Create executable `Tools/SmokeTest/run-stage3-core.sh` compiling `Tools/SmokeTest/Stage3CoreTest.swift` against `PiCode/{Models,Harness,Services,Shared}/**/*.swift` with `swiftc -sdk "$SDK" -target "$(uname -m)-apple-macos27.0" -swift-version 6`.

- [ ] **Step 2: Run `run-stage3-core.sh` to verify it fails**

Run: `chmod +x Tools/SmokeTest/run-stage3-core.sh && ./Tools/SmokeTest/run-stage3-core.sh`
Expected: FAIL compilation (`cannot find 'MenuBarSummary' in scope` / `value of type 'PreferencesStore' has no member 'showMenuBarExtra'`).

- [ ] **Step 3: Implement `PiCode/Models/MenuBarSummary.swift`, `PiCode/Shared/UI/LiquidGlass.swift`, and `PreferencesStore.showMenuBarExtra`**

- In `PiCode/Models/MenuBarSummary.swift`: implement `MenuBarSessionItem` and `MenuBarSummary.build(from:maxTotalItems:)` matching the exact deduplication, priority (`lhs.attention > rhs.attention`, then `updatedAt` descending), unbounded attention/running retention, recent capping, and `badgeText` rules verified in Step 1. Zero third-party imports (`Foundation` only).
- In `PiCode/Shared/UI/LiquidGlass.swift`: implement `PiGlassSurfaceModifier<S: Shape>` and `View.piGlassSurface(...)` reading `@Environment(\.accessibilityReduceTransparency)`: when `true`, apply solid `fallbackFill` + optional `fallbackStroke` (`lineWidth: 1`) + optional `fallbackShadow` (`radius: 10, y: 4`); when `false`, build `Glass.regular`, apply `.tint(tint)` if non-nil and `.interactive()` if `interactive`, and apply `.glassEffect(glass, in: shape)`. Zero third-party imports (`SwiftUI` only).
- In `PiCode/Services/PreferencesStore.swift`: add `var showMenuBarExtra: Bool`, load with `defaults.object(forKey: Keys.showMenuBarExtra) as? Bool ?? true`, persist in `persist()`, add `Keys.showMenuBarExtra = "showMenuBarExtra"`.

- [ ] **Step 4: Implement `PiCode/App/AppSceneRouter.swift` and add non-breaking Stage 3 seams on `AppState.swift`**

- In `PiCode/App/AppSceneRouter.swift`:
  - Define `enum MainWindowScene { static let id = "main" }` and `enum SettingsWindowScene { static let id = "settings" }`.
  - Implement `@MainActor final class AppSceneRouter` storing `private var openWindowHandler: ((String) -> Void)?` (registered via `registerOpenWindow(_ action: OpenWindowAction)` plus an injectable `registerOpenWindowHandler(_ handler: @escaping (String) -> Void)` for unit testing!).
  - Implement `findMainWindow() -> NSWindow?` (prefer `window.identifier?.rawValue == MainWindowScene.id`, fallback to first `NSApp.windows` where `!(window is NSPanel)`, `window.identifier?.rawValue != SettingsWindowScene.id`, and `window.canBecomeMain`), `findSettingsWindow() -> NSWindow?` (`window.identifier?.rawValue == SettingsWindowScene.id`), `var isMainWindowVisible: Bool`, `showMainWindow()`, `toggleMainWindow()`, and `openSettings()` per Spec §5.1.
- In `PiCode/App/AppState.swift`:
  - Add `let sceneRouter = AppSceneRouter()`, `var inspectorPreferredWidth: CGFloat = 420`, `private(set) var splitDiffExpandRevision = 0`, `var pendingComposerFocus = false`, `private(set) var packagesRefreshTick = 0`.
  - Add `func requestPackagesRefresh() { packagesRefreshTick += 1 }`, `func requestComposerFocus()` (sets `pendingComposerFocus = true` and calls `run(.focusComposer)`), `func consumePendingComposerFocus() -> Bool` (returns and clears flag).
  - Add `var menuBarSummary: MenuBarSummary` combining active `controllers` and `projects.flatMap(\.sessions)` into `[MenuBarSessionItem]` and calling `MenuBarSummary.build(from:)`.
  - Keep existing `isSettingsPresented` and `maxInspectorWidth` intact for Task 1 so Task 1 compiles cleanly before Task 2's shell switch.

- [ ] **Step 5: Run smoke tests and Debug build to verify green**

Run:
- `./Tools/SmokeTest/run-stage3-core.sh` → Expected: ALL PASS
- `./Tools/SmokeTest/run-stage2-core.sh` → Expected: ALL PASS (zero third-party leakage into zero-dep layers)
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation build` → Expected: `BUILD SUCCEEDED`

- [ ] **Step 6: Commit Task 1**

```bash
git add PiCode/Models/MenuBarSummary.swift PiCode/Shared/UI/LiquidGlass.swift PiCode/App/AppSceneRouter.swift PiCode/Services/PreferencesStore.swift PiCode/App/AppState.swift Tools/SmokeTest/Stage3CoreTest.swift Tools/SmokeTest/run-stage3-core.sh
git commit -m "feat: add Stage 3 core models, glass surface modifier, and scene router"
```

---

### Task 2: Native macOS 27 Main Window Shell (`Window` + `NavigationSplitView` + `.toolbar` + `.inspector` + `SidebarFooterBar`)

**Files:**
- Create: `PiCode/Features/Sidebar/SidebarFooterBar.swift`
- Delete: `PiCode/Features/Root/AppRail.swift`
- Modify: `PiCode/Shared/UI/AppTheme.swift:79-277`
- Modify: `PiCode/App/AppState.swift:180-305, 790-835, 1140-1225`
- Modify: `PiCode/App/PreviewSupport.swift:50-70, 255-268`
- Modify: `PiCode/PiCodeApp.swift:44-68, 125-175`
- Modify: `PiCode/Features/Root/RootView.swift`
- Modify: `PiCode/Features/Root/SessionHeaderMenu.swift`
- Modify: `PiCode/Features/Sidebar/SidebarView.swift:22-275`
- Modify: `PiCode/Features/Sidebar/SidebarHeader.swift`
- Modify: `PiCode/Features/Packages/PackagesView.swift:28-141`
- Modify: `PiCode/Features/Settings/SettingsView.swift:13-30, 781-807`
- Modify: `Tools/SmokeTest/run-sidebar-align.sh`
- Modify: `Tools/SmokeTest/SidebarAlignTest.swift`
- Create: `PiCodeTests/Stage3Tests.swift`

**Interfaces:**
- Consumes: `MainWindowScene`, `SettingsWindowScene`, `AppSceneRouter` (Task 1), `AppState.inspectorPreferredWidth`, `splitDiffExpandRevision`, `packagesRefreshTick`, `consumePendingComposerFocus()`.
- Produces:
  - `struct SidebarFooterBar: View` (owns `Packages` toggle, `More` menu with all 6 commands, `UpdateButton`, and `Settings` button with `state.isUpdatingAnything` spinner)
  - `AppState.maxInspectorWidth(windowWidth:sidebarVisible:sidebarWidth:) -> CGFloat` (updated formula without `AppRailMetrics.width` / `WindowChromeMetrics.cardInset`)
  - `AppState.isInspectorPresentedInDetail: Bool` (`phase == .ready && !isPackagesVisible && isInspectorVisible`, preserving `isInspectorVisible` across `showPackages()`/`hidePackages()`)
  - Native `Window("PiCode", id: MainWindowScene.id)` + `Window("Settings", id: SettingsWindowScene.id)` in `PiCodeApp`

- [ ] **Step 1: Write failing tests in `PiCodeTests/Stage3Tests.swift` and update `Stage3CoreTest.swift`**

Create `PiCodeTests/Stage3Tests.swift` (`@testable import PiCode`) with tests covering Review Focus #1 & #3:
1. `testMaxInspectorWidthFormulaExcludesRemovedRailAndCardInset`: asserts `AppState.maxInspectorWidth(windowWidth: 1000, sidebarVisible: true, sidebarWidth: 268) == 412` (`1000 - 268 - 320`) and `AppState.maxInspectorWidth(windowWidth: 1000, sidebarVisible: false, sidebarWidth: 268) == 680` (`1000 - 320`).
2. `testRequestSplitDiffRoomCollapsesSidebarOnNarrowWindowAndBumpsPreferredWidth`: with `windowWidth = 1000`, `sidebarWidth = 268`, `isSidebarVisible = true`, `inspectorWidth = 420`, calling `state.requestSplitDiffRoom()` returns `true`, sets `state.isSidebarVisible == false`, `state.inspectorPreferredWidth >= 560`, and increments `state.splitDiffExpandRevision`; with `windowWidth = 820`, returns `false` without collapsing sidebar.
3. `testPackagesHidesInspectorWithoutLosingInspectorState`: configure `state` to `.ready` via `configureForPreview(phase: .ready, projects: [], expandedProjects: [], selectedProjectPath: nil, selectedSessionKey: nil, controllers: [:])`, set `state.isInspectorVisible = true`, assert `state.isInspectorPresentedInDetail == true`; call `state.showPackages()`, assert `state.isInspectorVisible == true`, `state.isPackagesVisible == true`, `state.isInspectorPresentedInDetail == false`; call `state.hidePackages()`, assert `state.isInspectorPresentedInDetail == true`.
4. `testPendingComposerFocusConsumesOnce`: `state.requestComposerFocus()` sets `pendingComposerFocus = true`; first `consumePendingComposerFocus()` returns `true`, second returns `false`.
5. `testAppSceneRouterRoutesToMainAndSettingsWindowIDs`: injecting a recorder via `router.registerOpenWindowHandler` and invoking `openSettings()` / `showMainWindow()` (when no matching `NSWindow` exists) dispatches `SettingsWindowScene.id` and `MainWindowScene.id`.

- [ ] **Step 2: Run `PiCodeTests/Stage3Tests` to verify it fails**

Run: `xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation -only-testing:PiCodeTests/Stage3Tests`
Expected: FAIL (`maxInspectorWidth` formula mismatch due to old `AppRailMetrics.width` / `WindowChromeMetrics.cardInset`).

- [ ] **Step 3: Create `SidebarFooterBar.swift`, delete `AppRail.swift`, and clean `AppTheme.swift` / `AppState.swift` / `PreviewSupport.swift`**

- Create `PiCode/Features/Sidebar/SidebarFooterBar.swift`:
  - Move `UpdateButton` (adapted to compact `26pt` footer size) from `AppRail.swift`.
  - Render a single compact `HStack(spacing: 4)` (~`38pt` height, `.padding(.horizontal, 10)`, `.padding(.vertical, 6)`):
    - Leading: `Packages` toggle button (`HugeIcon("package", size: 15)`, highlighted when `state.isPackagesVisible`, clicking toggles `showPackages()` / `hidePackages()`), `More` menu (`HugeIcon("more-horizontal", size: 15)`, containing all 6 actions: `.createProject`, `.addProject`, `.refreshSessions`, `.revealPiDirectory`, `.checkForPiUpdates`, `Settings…`).
    - `Spacer(minLength: 0)`
    - Trailing: `UpdateButton(updater: state.updater)` (when release available), `Settings` button (`HugeIcon("settings-02", size: 15)` or mini `ProgressView` while `state.isUpdatingAnything`, calling `state.openSettings(tab: state.settingsTab)`).
- Delete `PiCode/Features/Root/AppRail.swift`.
- In `PiCode/Shared/UI/AppTheme.swift`: delete `WindowVibrancy`, `TitlebarDragArea`, `TitlebarDragNSView`, `SidebarColumnBackground`, and unused `chrome`, `chromeOpaque`, `sidebar` static properties.
- In `PiCode/App/AppState.swift`:
  - Delete `isSettingsPresented` and all assignments to it.
  - Add `var isInspectorPresentedInDetail: Bool { phase == .ready && !isPackagesVisible && isInspectorVisible }`.
  - Update `openSettings(tab:)` to set `settingsTab = tab` and call `sceneRouter.openSettings()`.
  - Update `maxInspectorWidth(windowWidth:sidebarVisible:sidebarWidth:)` to `max(minInspectorWidth, min(maxInspectorWidthCap, windowWidth - (sidebarVisible ? sidebarWidth : 0) - minCenterColumnWidth))`.
  - Update `requestSplitDiffRoom()` so whenever it grants Split room, it sets `inspectorPreferredWidth = max(inspectorPreferredWidth, Self.minSplitDiffInspectorWidth)` and increments `splitDiffExpandRevision += 1` (collapsing `isSidebarVisible = false` when needed).
- In `PiCode/App/PreviewSupport.swift` and `PiCode/Features/Settings/SettingsView.swift`: remove `isSettingsPresented` references so previews and Settings compile cleanly.

- [ ] **Step 4: Refactor `PiCodeApp.swift`, `RootView.swift`, `SessionHeaderMenu.swift`, `SidebarView.swift`, `SidebarHeader.swift`, and `PackagesView.swift`**

- In `PiCode/PiCodeApp.swift`:
  - Replace `WindowGroup { ... }.windowStyle(.hiddenTitleBar).windowToolbarStyle(.unifiedCompact)` with:
    - `Window("PiCode", id: MainWindowScene.id) { ... }.windowToolbarStyle(.unified)` + `.commands { ... }`
    - `Window("Settings", id: SettingsWindowScene.id) { if let state { SettingsView(state: state).frame(minWidth: 740, idealWidth: 820, minHeight: 520, idealHeight: 600).preferredColorScheme(state.preferences.appearance.colorScheme).environment(\.locale, state.preferences.effectiveLocale) } }.windowToolbarStyle(.unified).windowResizability(.contentMinSize)`
  - Update `PiCodeAppDelegate.userNotificationCenter(_:didReceive:)` to call `state.sceneRouter.showMainWindow()` (with `NSApp.activate()` fallback when `state` isn't attached yet).
- In `PiCode/Features/Root/RootView.swift`:
  - Replace `HStack { AppRail; contentCard/settingsCard }` + custom titlebar overlays + `WindowChromeMetrics` + `TitlebarIconButton` + `TitlebarNotificationsButton` + `isFullScreen` with native `NavigationSplitView(columnVisibility: $columnVisibility)`:
    - Sync `columnVisibility` bidirectionally with `state.isSidebarVisible` (`.all` ↔ `true`, `.detailOnly` ↔ `false`).
    - Sidebar column: `SidebarView(state: state, onOpenPalette: openPalette, onOpenSettings: { state.openSettings(tab: state.settingsTab) })` with `.navigationSplitViewColumnWidth(min: 220, ideal: 268, max: 380)` and `.onGeometryChange(for: CGFloat.self)` syncing `state.sidebarWidth`.
    - Detail column: `detailPane` with opaque `.background(AppTheme.background)`, `.navigationTitle(detailNavigationTitle)`, `.navigationSubtitle(detailNavigationSubtitle)`, and native `.toolbar`:
      - `ToolbarItemGroup(placement: .navigation)`: Back (`arrow-left-01`) & Forward (`arrow-right-01`).
      - `ToolbarItemGroup(placement: .primaryAction)`:
        - When `state.phase == .ready && state.isPackagesVisible`: Reload button (`state.requestPackagesRefresh()`) + `Done` button (`state.hidePackages()`).
        - When `state.phase == .ready && state.activeController != nil && !state.isPackagesVisible`: `SessionHeaderMenu` + `ToolbarSpacer(.fixed)` + Notifications button (`notification-01` + unread red dot) + Inspector toggle (`layout-align-right`, `⌥⌘I`).
    - Attach native `.inspector(isPresented: inspectorPresentedBinding)` on the detail view:
      - `InspectorView(state: state)` with `.inspectorColumnWidth(min: AppState.minInspectorWidth, ideal: state.inspectorPreferredWidth, max: AppState.maxInspectorWidthCap)` + `.onGeometryChange(for: CGFloat.self)` syncing measured `state.inspectorWidth` + lightweight standard-AppKit `InspectorSplitWidthSync` (`enclosingSplitView` divider adjustment on `state.splitDiffExpandRevision` if measured width `< 560` so Split Diff immediately opens to `560pt` without locking minimum width).
    - Register `@Environment(\.openWindow)` into `state.sceneRouter` in `.onAppear`; also check `if state.consumePendingComposerFocus() { composerFocusTick += 1 }` in `.onAppear` and when `state.activeController` changes.
    - Keep `toast`, `errorBanner` (no `titlebarHeight` top padding), `ExtensionDialogHost`, all `.sheet(item: $sheet)` cases, onboarding sheet, legacy v3 alert, and dirty close alert intact.
- In `PiCode/Features/Root/SessionHeaderMenu.swift`: replace `AppRailMetrics.iconSize` / `TitlebarIconButton.size` with crisp toolbar glyph styling (`HugeIcon(name: "more-horizontal", size: 15)`).
- In `PiCode/Features/Sidebar/SidebarView.swift` & `SidebarHeader.swift`:
  - Remove `.modifier(SidebarColumnBackground())` on `SidebarView` so macOS 27 `NavigationSplitView` provides native floating Liquid Glass sidebar.
  - Attach `.safeAreaInset(edge: .bottom, spacing: 0) { SidebarFooterBar(state: state, onOpenSettings: onOpenSettings) }` onto `list` (and show `SidebarFooterBar` even while indexing).
  - Clean `SidebarHeader` top padding (`padding(.top, 4)`, `padding(.bottom, 6)`) and leading margin (`SidebarStyle.sidebarMargin + SidebarStyle.projectIconRightShift - 2`) so it sits cleanly inside the `NavigationSplitView` safe area below the traffic lights.
  - Remove unused `titlebarRowCenter`, `topBarTopInset` from `SidebarStyle` (keeping `projectIconSize`, `projectIconOffset`, `iconTextSpacing`, `titleIndent`, `rowFont`, `rowMinHeight`, `rowHighlightFill`, `rowHighlightRadius`, `actionIdleOpacity`, `topBarButtonSize` intact for row geometry!).
- In `PiCode/Features/Packages/PackagesView.swift`: remove the duplicate top `header` bar, and add `.onChange(of: state.packagesRefreshTick)` to reload installed packages and refresh the gallery.

- [ ] **Step 5: Update `Tools/SmokeTest/run-sidebar-align.sh` and `Tools/SmokeTest/SidebarAlignTest.swift`**

- In `Tools/SmokeTest/SidebarAlignTest.swift`: remove `SidebarSearchDemo` and `measureSearchRow()` (which tested the deleted `.hiddenTitleBar` / `unifiedCompact` overlay); end `captureLook()` by calling `self.finish()`.
- In `Tools/SmokeTest/run-sidebar-align.sh`: retain all real sidebar alignment, pitch, regular weight, no-Section, no-Divider, resting micro-metadata, and attention priority checks, and add a check verifying `SidebarFooterBar` is mounted in `SidebarView.swift` and `SidebarColumnBackground` is absent.

- [ ] **Step 6: Run tests and Debug build to verify green**

Run:
- `./Tools/SmokeTest/run-sidebar-align.sh` → Expected: `RESULT: all checks passed`
- `./Tools/SmokeTest/run-stage3-core.sh` → Expected: ALL PASS
- `xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation -only-testing:PiCodeTests/Stage3Tests` → Expected: ALL PASS
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation build` → Expected: `BUILD SUCCEEDED`

- [ ] **Step 7: Commit Task 2**

```bash
git add -A
git commit -m "feat: refactor main window to native macOS 27 NavigationSplitView, toolbar, inspector, and sidebar footer"
```

---

### Task 3: Liquid Glass Floating Overlays & Reduce Transparency Fallbacks

**Files:**
- Modify: `PiCode/Features/Composer/ComposerView.swift:22-65, 117-290, 954-1001`
- Modify: `PiCode/Features/Composer/ComposerCompletionPanelController.swift`
- Modify: `PiCode/Features/Session/SessionView.swift:56-95, 168-186`
- Modify: `PiCode/Features/Conversation/ConversationView.swift:270-298`
- Modify: `PiCode/Features/Inspector/DiffReviewView.swift:80-175, 340-415, 565-630`
- Modify: `PiCode/Features/Root/RootView.swift` (toast overlay)
- Modify: `PiCodeTests/ComposerTests.swift`

**Interfaces:**
- Consumes: `View.piGlassSurface(...)` (`PiCode/Shared/UI/LiquidGlass.swift`, Task 1), `AppTheme`.
- Produces:
  - `ComposerSuggestionList(suggestions:selectedIndex:drawsShadow:drawsBackground:onSelect:onHover:)` (`drawsBackground: Bool = true` default; `false` inside `NSGlassEffectView` to forbid double material)
  - `ComposerCompletionPanelController.usesGlassEffect(reduceTransparency: Bool) -> Bool` (pure testable helper returning `!reduceTransparency`)

- [ ] **Step 1: Add failing test in `PiCodeTests/ComposerTests.swift`**

Add a test `testCompletionPanelGlassModeFollowsReduceTransparency`:
- Asserts `ComposerCompletionPanelController.usesGlassEffect(reduceTransparency: false) == true` and `ComposerCompletionPanelController.usesGlassEffect(reduceTransparency: true) == false`.
- Asserts `ComposerCompletionPanelController.backdropKind(reduceTransparency: false) == .glass` and `.solidFallback` when `reduceTransparency == true`.

- [ ] **Step 2: Run `ComposerTests` to verify it fails**

Run: `xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation -only-testing:PiCodeTests/ComposerTests`
Expected: FAIL (`type 'ComposerCompletionPanelController' has no member 'usesGlassEffect'`).

- [ ] **Step 3: Upgrade `ComposerView.swift` (Option A detached glass tray) and `SessionView.swift`**

- In `PiCode/Features/Composer/ComposerView.swift`:
  - Remove `-ComposerMetrics.contextStripOverlap` overlap layout (keep `ComposerMetrics.traySpacing: CGFloat = 6` and remove unused `contextStripOverlap` if unreferenced by tests; verify `run-composer.sh` first — `run-composer.sh` does NOT reference `contextStripOverlap`).
  - Wrap the tray (`if isTucked { ... }`) and `composerBox` inside `GlassEffectContainer(spacing: 8) { VStack(spacing: ComposerMetrics.traySpacing) { ... } }`:
    - Detached tray uses `RoundedRectangle(cornerRadius: 14, style: .continuous)` with `.piGlassSurface(in: RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: false, fallbackFill: AppTheme.composerContextFill, fallbackStroke: AppTheme.cardStroke)` and horizontal inset `ComposerMetrics.contextStripInset`.
    - `composerBox`: read `@Environment(\.accessibilityReduceTransparency) private var reduceTransparency`. When `!reduceTransparency`, apply `.glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: ComposerMetrics.cornerRadius, style: .continuous))`; when `reduceTransparency`, keep existing `.background(AppTheme.composerFill, in: RoundedRectangle(cornerRadius: ComposerMetrics.cornerRadius, style: .continuous))` + `composerTopHighlight` + `composerStroke` + `composerShadow`. Keep the `isDropTargeted` `2pt` `Color.accentColor` stroke overlay in BOTH modes! (Ensure the exact substring `in: RoundedRectangle(cornerRadius: ComposerMetrics.cornerRadius` remains present for `run-composer.sh`.)
  - Update `ComposerSuggestionList` to take `var drawsBackground: Bool = true`; only apply `.background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))` + `.overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(AppTheme.cardStroke))` when `drawsBackground == true`.
- In `PiCode/Features/Session/SessionView.swift`:
  - Keep `.overlay { composerLayer }` and `bottomInset: composerHeight + 16` untouched (preserving centered landing animation and `run-composer.sh`).
  - Update `composerFade`: read `@Environment(\.accessibilityReduceTransparency) private var reduceTransparency`. When `reduceTransparency`, keep `LinearGradient(colors: [backdrop.opacity(0), backdrop], startPoint: .top, endPoint: .bottom)` at `height: composerHeight + 28`; when `!reduceTransparency`, use a soft lightweight bottom feather (`LinearGradient(colors: [backdrop.opacity(0), backdrop.opacity(0.65)], startPoint: .top, endPoint: .bottom)` at `height: min(composerHeight, 96)`) so scrolled text softens gracefully at the bottom edge while still visibly refracting behind the Liquid Glass composer.

- [ ] **Step 4: Upgrade `ConversationView.swift`, `DiffReviewView.swift`, `RootView.swift` (Toast), and `ComposerCompletionPanelController.swift`**

- In `PiCode/Features/Conversation/ConversationView.swift`:
  - Replace the Jump-to-Latest pill's solid `.background(AppTheme.composerFill, in: Capsule())` + stroke with `.piGlassSurface(in: Capsule(), interactive: true, fallbackFill: AppTheme.composerFill, fallbackStroke: AppTheme.cardStroke)`.
- In `PiCode/Features/Inspector/DiffReviewView.swift`:
  - Move `commentPoolBar` out of `.overlay(alignment: .bottom)` onto native `.safeAreaBar(edge: .bottom, spacing: 0)` (rendering `commentPoolBar` when `!controller.diffComments.isEmpty`, `EmptyView()` otherwise), add `.scrollEdgeEffectStyle(.soft, for: .bottom)` on the Unified and Split `ScrollView`s, and simplify `contentBottomPadding` to `12` (no manual `68pt` overlay hack).
  - Style `commentPoolBar` with `.piGlassSurface(in: RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: true, fallbackFill: AppTheme.elevated, fallbackStroke: AppTheme.cardStroke, fallbackShadow: AppTheme.composerShadow)`.
- In `PiCode/Features/Root/RootView.swift`:
  - Upgrade `toast` from `.background(.regularMaterial, in: Capsule())` to `.piGlassSurface(in: Capsule(), interactive: state.toastAction != nil, fallbackFill: AppTheme.elevated, fallbackStroke: AppTheme.cardStroke)`.
- In `PiCode/Features/Composer/ComposerCompletionPanelController.swift`:
  - Add `enum BackdropKind: Equatable { case glass, solidFallback }`, `static func usesGlassEffect(reduceTransparency: Bool) -> Bool { !reduceTransparency }`, and `static func backdropKind(reduceTransparency: Bool) -> BackdropKind`.
  - Use `private static let cornerRadius: CGFloat = 12`.
  - When `usesGlassEffect(reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)` is `true`: wrap `hostingView` inside `NSGlassEffectView` (`style = .regular`, `cornerRadius = Self.cornerRadius`, `effectIsInteractive = true`, `glassView.contentView = hostingView`) as `panel.contentView`, and pass `drawsBackground: false` into `ComposerCompletionPanelContent` / `ComposerSuggestionList`.
  - When `false`: set `panel.contentView = hostingView` directly and pass `drawsBackground: true` so `ComposerSuggestionList` renders solid high-contrast `AppTheme.elevated` + `cardStroke`.
  - Observe `NSWorkspace.shared.notificationCenter` for `NSWorkspace.accessibilityDisplayOptionsDidChangeNotification` so toggling Reduce Transparency live rebuilds the panel backdrop cleanly on the next/active frame (and remove observer in `deinit`).

- [ ] **Step 5: Run `run-composer.sh` and Debug build to verify green**

Run:
- `./Tools/SmokeTest/run-composer.sh` → Expected: all structure checks PASS + `ComposerTests` ALL PASS
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation build` → Expected: `BUILD SUCCEEDED`

- [ ] **Step 6: Commit Task 3**

```bash
git add PiCode/Features/Composer/ComposerView.swift PiCode/Features/Composer/ComposerCompletionPanelController.swift PiCode/Features/Session/SessionView.swift PiCode/Features/Conversation/ConversationView.swift PiCode/Features/Inspector/DiffReviewView.swift PiCode/Features/Root/RootView.swift PiCodeTests/ComposerTests.swift
git commit -m "feat: upgrade floating controls and completion panel to macOS 27 Liquid Glass with Reduce Transparency fallbacks"
```

---

### Task 4: Pure Native `MenuBarExtra` Menu Bar Presence

**Files:**
- Create: `PiCode/Features/MenuBar/MenuBarPopoverView.swift`
- Modify: `PiCode/PiCodeApp.swift`
- Modify: `PiCode/App/AppState.swift` (ensure `menuBarSummary` handles ephemeral + active controllers + recent sessions cleanly and add `startNewChatFromExternalTrigger()` helper respecting `phase.isReady`)
- Modify: `PiCodeTests/Stage3Tests.swift`

**Interfaces:**
- Consumes: `MenuBarSummary`, `MenuBarSessionItem` (Task 1), `AppSceneRouter` (Task 1), `PreferencesStore.showMenuBarExtra` (Task 1).
- Produces:
  - `struct MenuBarPopoverView: View` (`@Bindable var state: AppState`)
  - `struct MenuBarStatusLabel: View` (`@Bindable var state: AppState`)
  - `AppState.openSessionFromExternalTrigger(controllerKey: String)` & `AppState.startNewChatFromExternalTrigger()` (shared by `MenuBarPopoverView` and Task 5 `GlobalShortcutsManager`!)

- [ ] **Step 1: Add failing tests in `PiCodeTests/Stage3Tests.swift`**

Add tests covering Review Focus #2 & #5:
1. `testAppStateMenuBarSummaryDeduplicatesAndPrioritizesActiveSessions`: construct a preview-configured `AppState` (via `#if DEBUG` `configureForPreview` or test fixture), verify `state.menuBarSummary` produces expected `attentionItems`, `runningItems`, and `recentItems` without duplicates.
2. `testStartNewChatFromExternalTriggerWhenNotReadyOnlyShowsMainWindow`: when `state.phase == .starting` (or `.needsPi`), calling `state.startNewChatFromExternalTrigger()` calls `sceneRouter.showMainWindow()` (verified via injected openWindow handler) and does NOT set `pendingComposerFocus = true` or alter `selectedSessionKey`.

- [ ] **Step 2: Run `PiCodeTests/Stage3Tests` to verify it fails**

Run: `xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation -only-testing:PiCodeTests/Stage3Tests`
Expected: FAIL (`value of type 'AppState' has no member 'startNewChatFromExternalTrigger'`).

- [ ] **Step 3: Implement `AppState` external-trigger helpers and `PiCode/Features/MenuBar/MenuBarPopoverView.swift`**

- In `PiCode/App/AppState.swift`:
  - `func openSessionFromExternalTrigger(controllerKey: String)`: calls `sceneRouter.showMainWindow()`, `hidePackages()`, and if `phase.isReady`, `Task { await openSession(forControllerKey: controllerKey) }`.
  - `func startNewChatFromExternalTrigger()`: calls `sceneRouter.showMainWindow()`; guards `phase.isReady` before calling `hidePackages()`, setting `pendingComposerFocus = true`, and running `Task { await newChatInCurrentProject(); requestComposerFocus() }`.
- Create `PiCode/Features/MenuBar/MenuBarPopoverView.swift`:
  - `MenuBarStatusLabel`: renders monochrome template SF Symbol (e.g. `terminal` when idle, `terminal.fill` when active/attention) + optional compact `Text(verbatim: badge)` when `summary.badgeText != nil` (respecting macOS menu bar etiquette — no colored background pills, no blinking).
  - `MenuBarPopoverView`: fixed width `320pt`, registers `@Environment(\.openWindow)` into `state.sceneRouter` on `.onAppear`:
    - Header row: `PiCode` title + status summary (`"\(runningCount) running"` / `"\(attentionCount) need attention"` when non-zero).
    - Scrollable body (`maxHeight: 340`):
      - `Needs Attention` section (orange dot `.needsInput`, red dot `.failed`, accent dot `.unreadDone`)
      - `Running` section (mini `ProgressView`)
      - `Recent` section
      - Empty state when `summary.isEmpty` (`No sessions yet` + `Open PiCode` button)
      - Each row displays title (`lineLimit(1)`), trailing quiet `projectName`, and clicking dismisses the popover (`dismiss()`) and calls `state.openSessionFromExternalTrigger(controllerKey: item.controllerKey)`.
    - Divider + compact footer:
      - Primary row: `New Chat` button (`dismiss()` + `state.startNewChatFromExternalTrigger()`) & `Show PiCode` / `Hide PiCode` button (computed from `state.sceneRouter.isMainWindowVisible`, calls `dismiss()` + `state.sceneRouter.toggleMainWindow()`).
      - Utility row: `Settings…` (`dismiss()` + `state.openSettings(tab: state.settingsTab)`) & `Quit PiCode` (`NSApp.terminate(nil)`).

- [ ] **Step 4: Mount `MenuBarExtra(isInserted:)` in `PiCode/PiCodeApp.swift`**

In `PiCodeApp.body`:
- Guard on `if let state` (so `isRunningUnitTests == true` never inserts a `MenuBarExtra`):
  ```swift
  MenuBarExtra(
      isInserted: Binding(
          get: { state.preferences.showMenuBarExtra },
          set: {
              state.preferences.showMenuBarExtra = $0
              state.preferences.persist()
          }
      )
  ) {
      MenuBarPopoverView(state: state)
          .preferredColorScheme(state.preferences.appearance.colorScheme)
          .environment(\.locale, state.preferences.effectiveLocale)
  } label: {
      MenuBarStatusLabel(state: state)
  }
  .menuBarExtraStyle(.window)
  ```

- [ ] **Step 5: Run tests and Debug build to verify green**

Run:
- `xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation -only-testing:PiCodeTests/Stage3Tests` → Expected: ALL PASS
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation build` → Expected: `BUILD SUCCEEDED`

- [ ] **Step 6: Commit Task 4**

```bash
git add PiCode/Features/MenuBar/MenuBarPopoverView.swift PiCode/PiCodeApp.swift PiCode/App/AppState.swift PiCodeTests/Stage3Tests.swift
git commit -m "feat: add pure native macOS 27 MenuBarExtra session popover"
```

---

### Task 5: Global Keyboard Shortcuts (`sindresorhus/KeyboardShortcuts` 3.1.0+ via SPM)

**Files:**
- Modify: `PiCode.xcodeproj/project.pbxproj`
- Create: `PiCode/Features/Shortcuts/GlobalShortcutsManager.swift`
- Modify: `PiCode/PiCodeApp.swift`
- Modify: `PiCodeTests/Stage3Tests.swift`
- Modify: `Tools/SmokeTest/run-stage3-core.sh`

**Interfaces:**
- Consumes: `AppSceneRouter.toggleMainWindow()`, `AppState.startNewChatFromExternalTrigger()` (Task 4).
- Produces:
  - `extension KeyboardShortcuts.Name { static let toggleMainWindow = Self("toggleMainWindow"); static let quickNewChat = Self("quickNewChat") }` (both `initial: nil`)
  - `@MainActor final class GlobalShortcutsManager` (`install(state: AppState)`, `static func dispatchToggleMainWindow(state: AppState)`, `static func dispatchQuickNewChat(state: AppState)`)

- [ ] **Step 1: Add `sindresorhus/KeyboardShortcuts` (3.1.0+) to `PiCode.xcodeproj/project.pbxproj` and resolve SPM packages**

Add package reference `04C126403057E40000CFC5C2` (`https://github.com/sindresorhus/KeyboardShortcuts`, `upToNextMajorVersion: 3.1.0`), product dependency `04C126413057E40000CFC5C2` (`KeyboardShortcuts`), and framework build file `04C126423057E40000CFC5C2` to the `PiCode` app target in `PiCode.xcodeproj/project.pbxproj`.
Resolve packages:
Run: `xcodebuild -resolvePackageDependencies -project PiCode.xcodeproj -scheme PiCode`
Expected: resolves `KeyboardShortcuts` (`3.1.0` or newer 3.x) cleanly into `Package.resolved`.

- [ ] **Step 2: Write failing tests in `PiCodeTests/Stage3Tests.swift` and isolation guardrail in `run-stage3-core.sh`**

- In `PiCodeTests/Stage3Tests.swift`:
  1. `testGlobalShortcutNamesHaveNoInitialConflictDefault`: asserts `KeyboardShortcuts.Name.toggleMainWindow.initialShortcut == nil` and `KeyboardShortcuts.Name.quickNewChat.initialShortcut == nil` (or verifies via `GlobalShortcutsManager.defaultShortcutsAreUnassigned` if `KeyboardShortcuts` isn't linked into `PiCodeTests` directly — note: since `PiCodeTests` hosts `PiCode.app` via `@testable import PiCode`, expose `GlobalShortcutsManager.hasInitialShortcutBindings: Bool` on `GlobalShortcutsManager` so `PiCodeTests` stays free of extra link requirements!).
  2. `testGlobalShortcutsDispatchRoutesThroughAppState`: verifies `GlobalShortcutsManager.dispatchToggleMainWindow(state:)` invokes `sceneRouter` main-window open and `GlobalShortcutsManager.dispatchQuickNewChat(state:)` respects `phase.isReady`.
- In `Tools/SmokeTest/run-stage3-core.sh`: add static grep check asserting `import KeyboardShortcuts` NEVER appears in `PiCode/Models/`, `PiCode/Harness/`, `PiCode/Services/`, `PiCode/Shared/`, or `PiCode/App/AppState.swift`.

- [ ] **Step 3: Implement `PiCode/Features/Shortcuts/GlobalShortcutsManager.swift` and wire into `PiCodeApp.swift`**

- Create `PiCode/Features/Shortcuts/GlobalShortcutsManager.swift`:
  - `import KeyboardShortcuts`
  - Define `KeyboardShortcuts.Name.toggleMainWindow` (`Self("toggleMainWindow")`, no `initial:`) and `.quickNewChat` (`Self("quickNewChat")`, no `initial:`).
  - Implement `@MainActor final class GlobalShortcutsManager`:
    - `static var hasInitialShortcutBindings: Bool { KeyboardShortcuts.Name.toggleMainWindow.initialShortcut != nil || KeyboardShortcuts.Name.quickNewChat.initialShortcut != nil }`
    - `static func dispatchToggleMainWindow(state: AppState) { state.sceneRouter.toggleMainWindow() }`
    - `static func dispatchQuickNewChat(state: AppState) { state.startNewChatFromExternalTrigger() }`
    - `func install(state: AppState)`: registers `KeyboardShortcuts.onKeyUp(for: .toggleMainWindow)` and `KeyboardShortcuts.onKeyUp(for: .quickNewChat)` calling the static dispatch helpers with `[weak state]`.
- In `PiCode/PiCodeApp.swift`:
  - Hold `private let shortcutsManager = GlobalShortcutsManager()` on `PiCodeApp` (or `PiCodeAppDelegate`).
  - Inside `PiCodeApp.init()`, ONLY AFTER the `guard !Self.isRunningUnitTests` early return, call `shortcutsManager.install(state: appState)`.

- [ ] **Step 4: Run tests and Debug build to verify green**

Run:
- `./Tools/SmokeTest/run-stage3-core.sh` → Expected: ALL PASS (including `KeyboardShortcuts` isolation check)
- `./Tools/SmokeTest/run-stage2-core.sh` → Expected: ALL PASS
- `xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation -only-testing:PiCodeTests/Stage3Tests` → Expected: ALL PASS
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation build` → Expected: `BUILD SUCCEEDED`

- [ ] **Step 5: Commit Task 5**

```bash
git add PiCode.xcodeproj/project.pbxproj PiCode.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved PiCode/Features/Shortcuts/GlobalShortcutsManager.swift PiCode/PiCodeApp.swift PiCodeTests/Stage3Tests.swift Tools/SmokeTest/run-stage3-core.sh
git commit -m "feat: add isolated KeyboardShortcuts global hotkeys for window toggle and quick new chat"
```

---

### Task 6: Standalone macOS 27 Native Settings Window (`NavigationSplitView` Glass Sidebar, Menu Bar Setting & `ShortcutsSettingsView`)

**Files:**
- Create: `PiCode/Features/Shortcuts/ShortcutsSettingsView.swift`
- Modify: `PiCode/Features/Settings/SettingsView.swift`
- Modify: `PiCode/Features/Settings/SettingsComponents.swift`
- Modify: `PiCodeTests/Stage3Tests.swift`

**Interfaces:**
- Consumes: `KeyboardShortcuts.Name.toggleMainWindow` & `.quickNewChat` (Task 5), `PreferencesStore.showMenuBarExtra` (Task 1), `PaletteCommand.allCases` (`PiCode/App/PaletteCommand.swift`), `SettingsSection` / `SettingsRow` / `SettingsBlock` (`SettingsComponents.swift`).
- Produces:
  - `SettingsTab.shortcuts` (`group: .personal`, `systemImage: "command"`)
  - `struct ShortcutsSettingsView: View` (isolated in `Features/Shortcuts/` so `SettingsView.swift` stays free of `import KeyboardShortcuts`!)

- [ ] **Step 1: Add failing test in `PiCodeTests/Stage3Tests.swift`**

Add `testSettingsTabsIncludeShortcutsInPersonalGroup`:
- Asserts `SettingsTab.allCases.contains(.shortcuts)`, `SettingsTab.shortcuts.group == .personal`, `SettingsTab.shortcuts.systemImage == "command"`, and `ShortcutsSettingsView.inAppShortcutCommands` contains `.newSession`, `.focusComposer`, `.toggleInspector`, `.toggleSidebar`, `.toggleTerminal`, `.openSettings` (all sourced dynamically from `PaletteCommand.allCases.filter { $0.shortcutHint != nil }`).

- [ ] **Step 2: Run `Stage3Tests` to verify it fails**

Run: `xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation -only-testing:PiCodeTests/Stage3Tests`
Expected: FAIL (`type 'SettingsTab' has no member 'shortcuts'`).

- [ ] **Step 3: Create `PiCode/Features/Shortcuts/ShortcutsSettingsView.swift`**

- `import KeyboardShortcuts` & `import SwiftUI`
- `struct ShortcutsSettingsView: View`:
  - `static var inAppShortcutCommands: [PaletteCommand]` returning `PaletteCommand.allCases.filter { $0.shortcutHint != nil }`.
  - Uses `SettingsPage`:
    - `SettingsSection("Global Shortcuts", caption: "Optional system-wide shortcuts that work from any app. Unset by default so they never conflict with your existing tools.")`:
      - `SettingsRow("Toggle PiCode Window", detail: "Show or hide the PiCode window from anywhere.")` → `KeyboardShortcuts.Recorder(for: .toggleMainWindow)`
      - `SettingsRow("Quick New Chat", detail: "Bring PiCode to the front, start a new chat, and focus the composer.")` → `KeyboardShortcuts.Recorder(for: .quickNewChat)`
    - `SettingsSection("In-App Shortcuts")`:
      - Iterates `Self.inAppShortcutCommands` rendering each command's `title` and a crisp monospaced shortcut badge capsule (`command.shortcutHint`).

- [ ] **Step 4: Upgrade `SettingsView.swift` and `SettingsComponents.swift` to macOS 27 Native `NavigationSplitView`**

- In `PiCode/Features/Settings/SettingsView.swift`:
  - Add `case shortcuts` to `SettingsTab` (`group: .personal`, `title: L10n.string("Shortcuts")`, `systemImage: "command"`).
  - Refactor `SettingsView.body` to native `NavigationSplitView`:
    - Sidebar: `List(selection: $state.settingsTab)` over `SettingsTab.Group.allCases`, using `Section(group.title)` + `ForEach(tabs)` with `Label(tab.title, huge: tab.systemImage).tag(tab)`, `.listStyle(.sidebar)`, `.navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 256)` (native macOS 27 floating Liquid Glass sidebar, matching System Settings!).
    - Detail: switches on `state.settingsTab` (including `case .shortcuts: ShortcutsSettingsView()`), framed cleanly (`maxWidth: 760`), `.scrollEdgeEffectStyle(.soft, for: .top)`, `.navigationTitle(state.settingsTab.title)`, `.toolbar` hosting `UpdateAllHarnessesButton(state: state)` when `state.settingsTab == .pi && state.harnesses.descriptors.count > 1`, and registers `@Environment(\.openWindow)` into `state.sceneRouter` on `.onAppear`.
    - Remove manual `menu`, `header` (`LinearGradient`), and `SettingsMetrics.headerHeight` top gap.
  - In `GeneralSettings`: add `SettingsSection("Menu Bar")` with `SettingsRow("Show PiCode in Menu Bar", detail: "Keep a compact status icon in the menu bar to monitor background sessions and jump back quickly.")` bound to `state.preferences.showMenuBarExtra` (`persist()` on set).
- In `PiCode/Features/Settings/SettingsComponents.swift`:
  - Update `SettingsPage` padding (`padding(.horizontal, 24)`, `padding(.top, 20)`, `padding(.bottom, 32)` — no `SettingsMetrics.headerHeight` dead band) and refine `SettingsSection` card geometry (`cornerRadius: 14`, crisp `AppTheme.settingsCard` + hairline `AppTheme.cardStroke`).

- [ ] **Step 5: Run tests and Debug build to verify green**

Run:
- `xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation -only-testing:PiCodeTests/Stage3Tests` → Expected: ALL PASS
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation build` → Expected: `BUILD SUCCEEDED`

- [ ] **Step 6: Commit Task 6**

```bash
git add PiCode/Features/Shortcuts/ShortcutsSettingsView.swift PiCode/Features/Settings/SettingsView.swift PiCode/Features/Settings/SettingsComponents.swift PiCodeTests/Stage3Tests.swift
git commit -m "feat: upgrade Settings to native macOS 27 split-view window with Shortcuts and Menu Bar preferences"
```

---

### Task 7: Bilingual Localization (`Localizable.xcstrings`), Final Architectural Guardrails & Full Verification Suite

**Files:**
- Modify: `PiCode/Localizable.xcstrings`
- Modify: `Tools/SmokeTest/run-stage3-core.sh`

**Interfaces:**
- Consumes: All Stage 3 source files from Tasks 1–6.
- Produces: Complete `en` + `zh-Hans` localization catalog parity and finalized Stage 3 architectural guardrails.

- [ ] **Step 1: Audit all new strings with `verify-localization.py` and populate `Localizable.xcstrings`**

Run: `python3 Tools/SmokeTest/verify-localization.py`
Identify every missing or untranslated `zh-Hans` entry introduced across Tasks 1–6 (e.g., `Shortcuts`, `Global Shortcuts`, `In-App Shortcuts`, `Toggle PiCode Window`, `Quick New Chat`, `Menu Bar`, `Show PiCode in Menu Bar`, `Needs Attention`, `Running`, `Recent`, `Show PiCode`, `Hide PiCode`, `Quit PiCode`, `Open PiCode`, and all new subtitles/tooltips/accessibility labels).
Add accurate, idiomatic Simplified Chinese translations to `PiCode/Localizable.xcstrings` matching existing `Pie` tone and terminology.

- [ ] **Step 2: Finalize static architectural guardrails in `Tools/SmokeTest/run-stage3-core.sh`**

Extend `Tools/SmokeTest/run-stage3-core.sh` to assert:
1. `import KeyboardShortcuts` exists ONLY in `PiCode/Features/Shortcuts/` (and `PiCode/PiCodeApp.swift` if needed) — zero matches in `Models/`, `Harness/`, `Services/`, `Shared/`, `App/AppState.swift`, or `Features/Settings/`.
2. Deleted legacy chrome symbols (`WindowVibrancy`, `TitlebarDragNSView`, `AppRail`, `WindowChromeMetrics`, `isSettingsPresented`, `SidebarColumnBackground`) have ZERO occurrences under `PiCode/`.
3. Reduce Transparency coverage: `accessibilityReduceTransparency` is referenced in `PiCode/Shared/UI/LiquidGlass.swift`, `PiCode/Features/Composer/ComposerView.swift`, and `PiCode/Features/Session/SessionView.swift`; `accessibilityDisplayShouldReduceTransparency` is referenced in `PiCode/Features/Composer/ComposerCompletionPanelController.swift`.
4. Anti-glass content reading guardrail: `ConversationView.swift`, `CodeEditorTabView.swift`, `DiffReviewView.swift`, and `TerminalPanel.swift` still apply opaque `AppTheme.background` (or native terminal background) and never apply `.glassEffect` to their content reading area.
5. `PiCodeApp.swift` guards `MenuBarExtra` and `GlobalShortcutsManager` under `isRunningUnitTests` (`if let state`).

- [ ] **Step 3: Run the complete verification matrix**

Run every check sequentially and confirm all pass with zero failures:
1. `./Tools/SmokeTest/run-stage3-core.sh`
2. `./Tools/SmokeTest/run-stage2-core.sh`
3. `./Tools/SmokeTest/run-project-creation.sh`
4. `./Tools/SmokeTest/run-sidebar-align.sh`
5. `./Tools/SmokeTest/run-composer.sh`
6. `python3 Tools/SmokeTest/verify-localization.py`
7. `./Tools/SmokeTest/run-localization.sh`
8. `xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation`
9. `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -configuration Debug -skipPackagePluginValidation build`
10. `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -configuration Release -skipPackagePluginValidation build`
11. `git diff --check`

- [ ] **Step 4: Commit Task 7**

```bash
git add PiCode/Localizable.xcstrings Tools/SmokeTest/run-stage3-core.sh
git commit -m "chore: complete Stage 3 localization and verification guardrails"
```
