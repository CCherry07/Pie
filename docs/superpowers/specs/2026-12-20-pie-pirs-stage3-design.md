# Pie（PiCode）阶段 3 设计文档：macOS 27 Liquid Glass 原生重构、菜单栏常驻与全局快捷键

- **日期：** 2026-12-20
- **状态：** Approved
- **仓库：** `/Users/bytedance/Documents/pi-rs-community/Pie`（基线提交 `7923c8c` on `main`）
- **目标平台：** macOS 27.0+（Xcode 27.3 / `MacOSX27.3.sdk` / Swift 6.0）

---

## 1. 意图与动机（Intent & Why）

阶段 2 完成后，`Pie` 已经具备完整的原生 coding-agent 工作台能力（Textual Markdown 与 `path:line` 跳转、右栏多标签 Inspector、Unified/Split Diff 与行级评论、内嵌 `CodeEditSourceEditor` 编辑器、底部双模式 `SwiftTerm` 终端、系统通知与侧边栏注意力状态点）。

但从视觉与桌面壳层来看，`Pie` 仍停留在 pre-macOS 26/27 范式：
- 主窗口采用 `.windowStyle(.hiddenTitleBar)` + 手绘 `TitlebarDragNSView` + `NSVisualEffectView(.sidebar)` + 固定 `52pt` 外置 `AppRail` + 整块圆角 `contentCard`；
- 全项目 **0 处**使用 macOS 27 Liquid Glass API（`.glassEffect`、`GlassEffectContainer`、`.scrollEdgeEffectStyle`、`NSGlassEffectView`），**0 处**响应系统 `accessibilityReduceTransparency`；
- `Settings` 仍以 `settingsCard` 覆盖替换主窗口内容，无法与会话并排查看；
- 当多个后台 Agent 会话正在运行时，缺少菜单栏常驻状态入口，也缺少跨应用一键唤起窗口或快速开聊的全局快捷键。

**阶段 3 的核心目标：** 将 `Pie` 彻底升级为纯正 **macOS 27 Liquid Glass 原生桌面形态**，同时补齐高频桌面工作流所需的 **菜单栏常驻** 与 **全局快捷键**，并坚持 Codex / Linear / Zed 式的视觉克制：

> **材质分层铁律：**
> - **Liquid Glass 仅属于导航层与悬浮控制层**（侧边栏、工具栏胶囊、浮动输入框、回到底部胶囊、Diff 评论池浮条、Toast、补全浮窗、独立设置窗侧边栏、菜单栏弹层）。
> - **内容阅读与代码编辑区严格保持不透明高对比底色**（`AppTheme.background`：`#171717` 深色 / `#FFFFFF` 浅色），确保长对话、代码、Diff 和终端在长时间编码时清晰无眩光。

---

## 2. 目标、非目标与反目标

### 2.1 目标（Goals）
1. **原生主窗口外壳：** 将主窗口重构为单实例 `Window("PiCode", id:)` + `NavigationSplitView` + 原生 `.toolbar` Liquid Glass 胶囊组 + `.navigationTitle`/`.navigationSubtitle` + `.inspector(isPresented:)`。
2. **移除外置 `AppRail`：** 彻底移除 `52pt` 左侧 `AppRail`、`WindowVibrancy`、`TitlebarDragArea`/`TitlebarDragNSView`、`WindowChromeMetrics` 和外层 `contentCard` 边框，使浮玻璃侧边栏直接贴合窗口左边沿；将 `Packages`、`More`、`UpdateButton`、`Settings` 收纳至侧边栏底部紧凑 footer。
3. **Liquid Glass 悬浮控制层与无障碍降级：** 为浮动 `ComposerView`（含上方分离式玻璃托盘）、Jump-to-Latest 胶囊、Diff `commentPoolBar`（原生 `.safeAreaBar(edge: .bottom)` + `.scrollEdgeEffectStyle(.soft, for: .bottom)`）、Toast、AppKit 补全 `NSPanel` 升级原生 macOS 27 Liquid Glass，并统一在系统开启 **减少透明度（Reduce Transparency）** 时无损回退至现有高对比 `AppTheme` 实体表面。
4. **独立原生 `Settings` 窗口（`⌘,`）：** 移除嵌在主窗口内的 `settingsCard`，升级为 macOS 单实例独立 `Window("Settings", id:)` 窗口（由 `CommandGroup(replacing: .appSettings)` 绑定 `⌘,`），采用可缩放 `NavigationSplitView` 浮玻璃侧边栏 + 冷静分组卡片层次，新增 `Shortcuts` 标签与 `Menu Bar` 偏好开关。
5. **纯原生 `MenuBarExtra` 菜单栏常驻：** 使用 SwiftUI 原生 `MenuBarExtra(isInserted:)` + `.menuBarExtraStyle(.window)` 呈现后台/待关注/最近会话列表，支持一键唤起主窗跳转会话、快速新建对话、显示/隐藏主窗、打开设置与退出。
6. **全局快捷键：** 通过唯一新增 SPM 依赖 `sindresorhus/KeyboardShortcuts`（3.1.0+，Swift 6 原生）提供两个用户可自由录制的全局热键：**显示/隐藏 PiCode 主窗口**、**全局快速新建对话并聚焦输入框**。
7. **双语与验证完整：** 新增全部文案在 `Localizable.xcstrings` 保持 `en` + `zh-Hans` 一致；更新侧边栏对齐验证脚本、补齐阶段 3 单元测试与源码边界守卫，保证 Debug / Release 全量构建及全部测试通过。

### 2.2 非目标（Non-Goals）
- 不改动 `pi-rs` RPC 协议、会话 JSONL 读写、Markdown 渲染、Diff 算法、编辑器缓冲或 PTY 终端核心逻辑。
- 不将 `Pie` 变成无 Dock 图标的纯菜单栏 `.accessory` 应用（继续作为标准 `.regular` 应用运行；关闭主窗后后台会话保持运行，可通过 Dock / 菜单栏 / 全局快捷键重新打开主窗）。
- 不支持多主窗口或多份独立 `AppState` 实例。
- 不引入 `MenuBarExtraAccess`、`Luminare` 或 `SwiftUIIntrospect`。
- 不在本阶段增加开机自启动（`SMAppService`）或自定义菜单栏右键菜单。

### 2.3 反目标（Anti-Goals — 即使技术可用也视为失败）
- **过度玻璃化（Glass-on-Content）：** 给 Transcript 正文、代码编辑器、Diff 代码行、终端内容区套透明或玻璃效果。
- **双重材质叠加：** 在已有 `.glassEffect` 或 `NSGlassEffectView` 的容器内保留旧 `.regularMaterial` 或双重边框阴影，导致发灰发糊。
- **破坏独立 `swiftc` Smoke Harness：** 在 `PiCode/Models/`、`PiCode/Harness/`、`PiCode/Services/`、`PiCode/Shared/` 或 `PiCode/App/AppState.swift` 中引入 `import KeyboardShortcuts`。
- **抢占用户全局热键：** 默认预绑定 `⌥Space` / `⌘Space` 等高频热键与 Raycast / Alfred / 输入法 / IDE 冲突。
- **私有 API / 视图树反射：** 通过私有 SwiftUI/AppKit 类名或递归 `NSView` 黑盒探测来改写工具栏或菜单栏。

---

## 3. 约束与技术基线（Constraints）

- **工具链与部署目标：** `MACOSX_DEPLOYMENT_TARGET = 27.0`、`SWIFT_VERSION = 6.0`、Xcode 27.3、`DEVELOPMENT_TEAM = 86R6A58X39`。
- **工程结构：** `PiCode.xcodeproj` 使用 `PBXFileSystemSynchronizedRootGroup`，新增文件放入 `PiCode/` 自动加入主 target，放入 `PiCodeTests/` 自动加入测试 target；命令行 `xcodebuild` 必须携带 `-skipPackagePluginValidation`（兼容现有 `SwiftTerm` / `CodeEditSourceEditor` SPM build tool plugins）。
- **无 App Sandbox：** `PiCode.entitlements` 为空，`KeyboardShortcuts`（Carbon/HIToolbox 全局热键）可直接注册生效，无需引导用户授权辅助功能（Accessibility）。
- **SPM 依赖隔离边界：**
  - 唯一新增 SPM 包：`https://github.com/sindresorhus/KeyboardShortcuts`（`upToNextMajorVersion: 3.1.0`，Swift 6 原生；注意 3.x API 使用 `initial:` 而非 2.x 的 `default:`）。
  - `import KeyboardShortcuts` 严格限定在 `PiCode/Features/Shortcuts/` 与 `PiCode/PiCodeApp.swift`。
  - `PiCode/Models/`、`PiCode/Harness/`、`PiCode/Services/`、`PiCode/Shared/` 继续保持 **零第三方 SPM 依赖**；阶段 3 新增的共享视图修饰器 `PiCode/Shared/UI/LiquidGlass.swift` 与菜单栏数据投影 `PiCode/Models/MenuBarSummary.swift` 仅依赖系统框架。
- **已核实的 `MacOSX27.3.sdk` API：**
  - SwiftUI / SwiftUICore：`Glass`（`.regular` / `.clear` / `.identity` / `.tint(_:)` / `.interactive(_:)`）、`.glassEffect(_:in:)`、`GlassEffectContainer(spacing:)`、`.safeAreaBar(edge:alignment:spacing:content:)`、`.scrollEdgeEffectStyle(_:for:)`、`ToolbarSpacer(_:placement:)`、`.sharedBackgroundVisibility(_:)`、`NavigationSplitView`、`.navigationSplitViewColumnWidth(min:ideal:max:)`、`.inspector(isPresented:)`、`.inspectorColumnWidth(min:ideal:max:)`、`Window(_:id:)`、`.windowResizability(_:)`、`MenuBarExtra(isInserted:content:label:)`、`@Environment(\.openWindow)`。
  - AppKit：`NSGlassEffectView`（`contentView`、`cornerRadius`、`tintColor`、`style: .regular/.clear`、`effectIsInteractive: Bool`）、`NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency`、`NSWorkspace.accessibilityDisplayOptionsDidChangeNotification`。
- **单元测试守卫：** `PiCodeApp.isRunningUnitTests` 为 `true` 时，不创建 `AppState`、不插入 `MenuBarExtra`、不注册全局快捷键回调，保证 `xcodebuild test` 干净无副作用。

---

## 4. 架构方案对比与决策（Approaches）

在架构选型中，我们评估了三个真实可行的方案：

| 维度 | 方案 1：纯原生 macOS 27 + 仅 `KeyboardShortcuts`（**已选定**） | 方案 2：原生 macOS 27 + `KeyboardShortcuts` + `MenuBarExtraAccess` | 方案 3：原生 macOS 27 + `KeyboardShortcuts` + `Luminare` |
| --- | --- | --- | --- |
| 新增 SPM 依赖 | 仅 1 个轻量纯 Swift 包（`KeyboardShortcuts 3.1+`） | 2 个包（`MenuBarExtraAccess` 依赖 AppKit 内部视图层级查找） | 2+ 个包（`Luminare` 及其自定义窗体/控件体系） |
| macOS 27 稳定性 | 100% 公开 API，无系统小版本升级碎裂风险 | macOS 26/27 对菜单栏状态项内部结构改动频繁，易退化 | 自定义暗色控件与 macOS 27 Liquid Glass 原生渲染易产生割裂 |
| 菜单栏能力 | 纯原生 `MenuBarExtra(isInserted:)` + `.window` 自动获得 Liquid Glass 弹层 | 额外获得右键菜单与 `NSStatusItem` 细粒度控制 | 同方案 1 |
| 设置页观感 | 原生 `Settings` + `NavigationSplitView` 浮玻璃侧栏 + 借鉴 Luminare 冷静卡片层次 | 同方案 1 | 高度定制化外观，但与主窗原生语言不一致 |

**用户选定方案 1**，核心考量是：**最大化利用 macOS 27 系统原生的 Liquid Glass 与场景基础设施，避免私有层级探测带来的脆弱性，仅用 `KeyboardShortcuts` 补足 SwiftUI 原生缺失的全局热键能力。**

---

## 5. 详细设计（Detailed Design）

### 5.1 应用场景架构与路由（`PiCodeApp` + `AppSceneRouter`）

`PiCodeApp` 由单一 `WindowGroup` 升级为三个协作的原生 macOS 场景：

```text
PiCodeApp
├── Window("PiCode", id: MainWindowScene.id)        // 单实例主工作台窗口 (.windowToolbarStyle(.unified))
├── Window("Settings", id: SettingsWindowScene.id)  // 单实例独立设置窗口 (⌘, 路由，可缩放 .windowToolbarStyle(.unified))
└── MenuBarExtra(isInserted: showMenuBarExtra)      // 菜单栏常驻弹层 (.menuBarExtraStyle(.window))
```

1. **主窗口与设置窗口均采用单实例 `Window` 场景（我们的工程决策）：**
   - `AppState` 是单实例应用状态，主窗口改用 `Window("PiCode", id: MainWindowScene.id)`（`MainWindowScene.id = "main"`）后，点击 Dock、菜单栏或全局快捷键唤窗时都能精准唤回或重建唯一主窗口，不会意外创建多个争抢同一 `AppState` 的副本窗口。
   - 设置窗口改用单实例 `Window("Settings", id: SettingsWindowScene.id)`（`SettingsWindowScene.id = "settings"`）并配合 `.windowToolbarStyle(.unified)` 与 `.windowResizability(.contentMinSize)`，由既有的 `CommandGroup(replacing: .appSettings)` 绑定 `⌘,`。这样可以 100% 规避 SwiftUI 字面 `Settings` 场景在 macOS 上对可缩放窗口和 `NavigationSplitView` 统一工具栏的历史限制，同时让 `AppSceneRouter` 只依赖一套统一的 `openWindow(id:)` 路由。
   - 主窗口移除 `.windowStyle(.hiddenTitleBar)`，采用 `.windowToolbarStyle(.unified)`，让 macOS 27 原生绘制交通灯、浮玻璃侧边栏顶部融合与工具栏 Liquid Glass 胶囊。
   - 保持主窗 `.frame(minWidth: 900, minHeight: 560)`、`.preferredColorScheme(...)`、`.environment(\.locale, ...)`。
   - `RootView.onDisappear` 保留关闭主窗时重置 `isInspectorVisible = false`、`isNotificationsVisible = false`；关闭主窗后应用不退出，后台运行中的 `PiSessionController` 与 `TerminalSessionManager` 持续工作。

2. **场景路由桥 `AppSceneRouter`（`PiCode/App/AppSceneRouter.swift`）：**
   - `@MainActor final class AppSceneRouter`，由 `AppState` 持有（`let sceneRouter = AppSceneRouter()`），零第三方依赖。
   - `RootView`、`SettingsView` 与 `MenuBarPopoverView` 在 `.onAppear` 注册 `@Environment(\.openWindow)`（SwiftUI 的 `OpenWindowAction` 为值类型应用级闭包，主窗关闭后仍可安全调用）。
   - 提供三个明确操作：
     - `showMainWindow()`：
       1. 先查找已存在的主窗口（优先匹配 `window.identifier?.rawValue == MainWindowScene.id`，其次匹配非 `SettingsWindowScene.id`、非 `NSPanel` 且 `canBecomeMain` 的窗口）；
       2. 若存在：若最小化则 `deminiaturize(nil)`，再 `makeKeyAndOrderFront(nil)` + `NSApp.activate()`；
       3. 若不存在（主窗已被 `⌘W` 关闭）：调用捕获的 `openWindow(id: MainWindowScene.id)` + `NSApp.activate()`。
     - `toggleMainWindow()`：
       - 若 `NSApp.isActive` 且主窗口可见且未最小化 → 调用 `NSApp.hide(nil)`，将焦点自然归还前一个应用；
       - 否则 → 调用 `showMainWindow()`。
     - `openSettings()`：
       - 查找已存在的 Settings 窗口（`window.identifier?.rawValue == SettingsWindowScene.id`），若存在则 `deminiaturize` + `makeKeyAndOrderFront(nil)` + `NSApp.activate()`；否则调用捕获的 `openWindow(id: SettingsWindowScene.id)` + `NSApp.activate()`。
   - **主窗刚重建时的聚焦衔接：** 在 `AppState` 上新增 `var pendingComposerFocus = false`。当全局快捷键或菜单栏触发「新建对话并聚焦」时，若主窗原本已关闭，先置位 `pendingComposerFocus = true` 再唤窗；`RootView` 在 `.onAppear` 及 `activeController` 就绪时消费该标记并递增 `composerFocusTick`，避免 `RootView` 尚未挂载时漏接 `commandTick`。
   - **系统通知点击修复：** `PiCodeAppDelegate.userNotificationCenter(_:didReceive:)` 改为调用 `state.sceneRouter.showMainWindow()`，解决主窗关闭状态下点击系统完成通知无法重新打开主窗的问题。
   - **`PiCodeCommands`：** `CommandGroup(replacing: .appSettings)` 的 `Settings… (⌘,)` 调用 `state.openSettings(tab: state.settingsTab)`（内部设置 `settingsTab` 并触发 `sceneRouter.openSettings()`）；其余菜单命令全部保留。

---

### 5.2 主窗口外壳重构（`NavigationSplitView` + 原生 `.toolbar` + `.inspector`）

#### 主窗口视觉布局草图

```text
┌─────────────────────────────────────────────────────────────────────────────────────────────────┐
│ ● ● ●  [◧] │ [< | >]  Session Title                      [···]  [🔔 | ◨]                       │
│            │          Project · main                                                            │
├────────────┼─────────────────────────────────────────────────────────┬──────────────────────────┤
│ Pi      🔍 │                                                         │ Changes | Context | ...  │
│            │   (Opaque high-contrast transcript, #171717 / #FFFFFF)  │ ──────────────────────── │
│ + New chat │                                                         │                          │
│            │   User bubble / Assistant Markdown / Tool groups        │  ChangesPane /           │
│ ▾ Pinned   │                                                         │  ContextPane /           │
│   📁 Pie   │                                                         │  CodeEditorTabView /     │
│     • chat │                                                         │  DiffReviewView          │
│ ▾ Projects │                      ╭─────────────────╮                │  (Opaque reading zone)   │
│   📁 pi-rs │                      │ ↓ Jump to latest│  (Glass pill)  │                          │
│     chat 1 │                      ╰─────────────────╯                │                          │
│     chat 2 │   ╭─────────────────────────────────────────────────╮   │  ╭────────────────────╮  │
│            │   │ Ask Pi anything…                                │   │  │ 2 comments [Insert]│  │
│ (Native    │   │ +  Access            ctx 24% · Claude · 🎙 · ↑  │   │  ╰────────────────────╯  │
│  Floating  │   ╰─────────────────────────────────────────────────╯   │   (Glass commentPoolBar) │
│  Liquid    │                (Floating Liquid Glass Composer)         │                          │
│  Glass     │ ─────────────────────────────────────────────────────── │                          │
│  Sidebar)  │  [TerminalPanel — Opaque SwiftTerm / Pi bash, optional] │                          │
├────────────┤                                                         │                          │
│ 📦  ··· ⚙ │  (Compact Sidebar Footer via .safeAreaInset(.bottom))   │                          │
└────────────┴─────────────────────────────────────────────────────────┴──────────────────────────┘
```

#### 清理的旧外壳代码
- 删除 `PiCode/Features/Root/AppRail.swift`（`UpdateButton` 迁至 `SidebarFooterBar` 复用）。
- 删除 `AppTheme.swift` 中的 `WindowVibrancy`、`TitlebarDragArea`、`TitlebarDragNSView`、`SidebarColumnBackground`，清理不再使用的 `AppTheme.chrome`、`AppTheme.chromeOpaque`、`AppTheme.sidebar`（保留所有仍被内容区与 Reduce Transparency 降级使用的 token）。
- 删除 `RootView.swift` 中的 `WindowChromeMetrics`、`contentCard`、`settingsCard`、`paneDivider`、`titlebarLeadingControls`、`titlebarTrailingControls`、`TitlebarIconButton`、`TitlebarNotificationsButton` 以及 `isFullScreen` 通知监听（原生 toolbar 在全屏下自动处理显示与隐藏）。
- 移除 `AppState.isSettingsPresented`（及 `PreviewSupport.swift` 中对应的旧参数）。

#### `NavigationSplitView` 与侧边栏（`SidebarView`）
- `RootView` 根结构为 `NavigationSplitView(columnVisibility: $columnVisibility)`：
  - `columnVisibility` 与 `state.isSidebarVisible` 双向同步（`.all` ↔ `true`，`.detailOnly` ↔ `false`），确保系统侧边栏切换按钮、`⌃⌘S` 菜单命令、Command Palette 和 Split Diff 自动收起侧边栏四者永远一致。
  - 侧边栏宽度：`.navigationSplitViewColumnWidth(min: 220, ideal: 268, max: 380)`；通过 `.onGeometryChange(for: CGFloat.self)` 同步实测宽度到 `state.sidebarWidth`。
  - **不再绘制自定义背景**：移除 `SidebarColumnBackground()`，由 macOS 27 `NavigationSplitView` + `.listStyle(.sidebar)` 原生提供贴边浮玻璃侧边栏，并自动适配系统 Reduce Transparency 与窗口失焦态。
  - **保留所有阶段 1/2 侧边栏视觉不变式**：
    - 项目名与会话标题严格左对齐（误差 ≤ `0.5pt`）；
    - 项目行与会话行同字号（13pt）、同常规字重（regular）、同行高节律（无多余垂直 padding）；
    - 无 `Section` 折叠箭头，点击项目行本身折叠/展开；
    - 会话行左侧 `11pt` 注意力槽位严格遵守 `.needsInput > isRunning > .failed > .unreadDone`；
    - 静止态微元信息（`+N -M` / 相对时间）仅在有活跃 controller 且未 hover 时显示；
    - 顶部保留精简 `SidebarHeader`（Harness 标题/多运行时切换菜单 + 搜索按钮 `⇧⌘P`），位于安全区内，不再使用针对 hiddenTitleBar 的 `trafficLightColumn` / `titlebarRowCenter` 偏移。
  - **底部紧凑 Footer（`SidebarFooterBar`，替代 `AppRail`）：**
    - 挂载方式：`SidebarView` 的 `List` 使用 `.safeAreaInset(edge: .bottom, spacing: 0)`，让列表内容柔和滚动经过底部栏，不添加生硬 `Divider()`（继续满足侧边栏无规则线约束）。
    - 控件排布（单行 `HStack`，高度约 `38pt`，图标 `15pt`）：
      - 左侧：
        - **Packages** 按钮（`package` 图标）：`state.isPackagesVisible` 时高亮；点击在 `showPackages()` 与 `hidePackages()` 间切换（便于不选其他会话也能一键退回当前对话）。
        - **More** 菜单（`more-horizontal` 图标）：完整保留原 `AppRail.moreMenu` 全部 6 项命令（New Project…、Open Project Folder…、Reload Sessions、Reveal Pi's Config Folder、Check Pi Version、Settings…）。
      - `Spacer(minLength: 0)`
      - 右侧：
        - **UpdateButton**（仅当 `state.updater.release != nil` 显示）：沿用原蓝色圆角进度/下载触发器，尺寸微调至适配 footer 行高（`26pt`）。
        - **Settings** 按钮（`settings-02` 图标）：当 `state.isUpdatingAnything` 时切换为 mini `ProgressView`，点击调用 `state.openSettings(tab: state.settingsTab)`，tooltip 显示 `Settings (⌘,)`。

#### Detail 列与原生 `.toolbar` 胶囊分组
- Detail 列保持不透明 `.background(AppTheme.background)`。
- **原生标题与副标题：**
  - 会话态（`state.phase == .ready && !state.isPackagesVisible && activeController != nil`）：
    - `.navigationTitle(headerTitle(for: controller))`
    - `.navigationSubtitle(headerSubtitle(for: controller))`：
      - 若 `headerTitle` 与 `controller.projectName` 不同，且存在 git 分支：`"\(controller.projectName) · \(branch)"`；
      - 若不同且无分支：`controller.projectName`；
      - 若相同且存在分支：`branch`；
      - 否则为空字符串。
  - Packages 态（`state.phase == .ready && state.isPackagesVisible`）：
    - `.navigationTitle(L10n.string("Packages"))`、`.navigationSubtitle("")`；
    - 移除 `PackagesView` 内部自绘 `header` 横条，避免双标题栏。
  - 其他态（`.starting` / `.needsPi` / `WelcomeView`）：`.navigationTitle("PiCode")`、`.navigationSubtitle("")`。
- **原生 `.toolbar`（macOS 27 自动呈现 Liquid Glass 胶囊组）：**
  - `ToolbarItemGroup(placement: .navigation)`：
    - Back（`arrow-left-01`，disabled when `!state.canGoBack`）
    - Forward（`arrow-right-01`，disabled when `!state.canGoForward`）
  - `ToolbarItemGroup(placement: .primaryAction)`：
    - 当处于 **Packages 态**：
      - Reload 按钮（触发 `PackagesView` 刷新，可通过 `AppState` 的 `packagesRefreshTick` 传递）
      - Done 按钮（`state.hidePackages()` 返回当前会话）
    - 当处于 **会话态**：
      - 第一胶囊组：`SessionHeaderMenu`（`…` 会话菜单，保留全部 Rename / Pin / New chat / Fork / Clone / Export / Copy / Open in Terminal & Finder & VS Code / Delete 动作）
      - `ToolbarSpacer(.fixed)`
      - 第二胶囊组（右栏控制语义分组）：
        - Notifications 按钮（`notification-01` + `unreadNotificationCount > 0` 时的紧凑红点；切换 `state.toggleNotifications()`）
        - Inspector 切换按钮（`layout-align-right`；切换 `state.toggleInspector()`；tooltip `⌥⌘I`）
- **Error Banner 位置：** 位于 detail 列安全区顶部，不再需要手写 `.padding(.top, WindowChromeMetrics.titlebarHeight)`。

#### 原生 `.inspector(isPresented:)` 与 Split Diff 宽度协商
- 在 `NavigationSplitView` 的 detail 上挂载 `.inspector(isPresented: inspectorPresentedBinding)`：
  - `inspectorPresentedBinding`：当 `state.phase == .ready && !state.isPackagesVisible` 时读写 `state.isInspectorVisible`；否则 `get` 返回 `false`、`set` 忽略（保留打开 Packages 时暂隐 Inspector、返回会话后自动恢复的语义）。
  - 内容为 `InspectorView(state: state)`，配置：
    `.inspectorColumnWidth(min: AppState.minInspectorWidth, ideal: state.inspectorPreferredWidth, max: AppState.maxInspectorWidthCap)`（`min: 300`，初始 `ideal: 420`，`max: 720`）。
  - `InspectorView` 上通过 `.onGeometryChange(for: CGFloat.self)` 回写实际渲染宽度到 `state.inspectorWidth`。
  - 保留 `InspectorCloseShortcutMonitor`（焦点在 Inspector 内时 `⌘W` 关闭当前动态标签，不误关主窗口）。
  - `InspectorView` 内所有代码/Diff/列表内容保持不透明 `AppTheme.background`。
- **更新 `AppState.maxInspectorWidth` 与 `requestSplitDiffRoom()`：**
  - 移除已删除的 `AppRailMetrics.width` 与 `WindowChromeMetrics.cardInset`：`max(minInspectorWidth, min(maxInspectorWidthCap, windowWidth - (sidebarVisible ? sidebarWidth : 0) - minCenterColumnWidth))`。
  - 当用户在 `DiffReviewView` 切到 `Split` 且实测 `inspectorWidth < 560`：
    1. 若当前 `maxInspectorWidth` 足够 `≥ 560`：将 `state.inspectorPreferredWidth = max(state.inspectorPreferredWidth, 560)`；
    2. 若不足但收起侧边栏后足够 `≥ 560`：设置 `state.isSidebarVisible = false`（同步收起 `columnVisibility = .detailOnly`）并设置 `state.inspectorPreferredWidth = max(state.inspectorPreferredWidth, 560)`；
    3. 否则返回 `false`，`DiffReviewView` 回退至 Unified 并显示既有宽度提示。
  - **实现期验证要求：** 需在 macOS 27 运行时实测已展开的 `.inspector` 是否随 `inspectorPreferredWidth` 变更立即拓宽至 `560pt`；若 SwiftUI 仅在初次展开时读取 `ideal`，实现者需通过标准公开 AppKit `NSSplitView`（无私有 API）或安全同步策略保证 Split 切换时立即展开到 `560pt`，且不锁死用户后续自由拖窄回 `300pt`。

---

### 5.3 Liquid Glass 悬浮表面与无障碍降级

#### 统一玻璃辅助修饰器（`PiCode/Shared/UI/LiquidGlass.swift`）
新建纯 SwiftUI 辅助文件（仅 `import SwiftUI`，无第三方依赖），封装所有悬浮控制层的材质与无障碍降级：

```swift
struct PiGlassSurfaceModifier<S: Shape>: ViewModifier {
    var shape: S
    var interactive: Bool = false
    var tint: Color? = nil
    var fallbackFill: Color
    var fallbackStroke: Color? = AppTheme.cardStroke
    var fallbackShadow: Color? = nil

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(fallbackFill, in: shape)
                .overlay {
                    if let fallbackStroke {
                        shape.stroke(fallbackStroke, lineWidth: 1)
                    }
                }
                .shadow(color: fallbackShadow ?? .clear, radius: fallbackShadow == nil ? 0 : 10, y: fallbackShadow == nil ? 0 : 4)
        } else {
            let base = Glass.regular
            let tinted = tint.map { base.tint($0) } ?? base
            let glass = interactive ? tinted.interactive() : tinted
            content
                .glassEffect(glass, in: shape)
        }
    }
}
```

#### 表面材质矩阵（全应用精确边界）

| 界面元素 | 所在文件 | 材质策略（默认） | Reduce Transparency 回退 | 备注 |
| --- | --- | --- | --- | --- |
| 主窗侧边栏 | `RootView` / `SidebarView` | macOS 27 `NavigationSplitView` 原生浮玻璃 | 系统自动回退 | 移除 `SidebarColumnBackground` 与 `WindowVibrancy` |
| 主窗工具栏按钮组 | `RootView` `.toolbar` | macOS 27 原生 Liquid Glass 胶囊 | 系统自动回退 | 语义双胶囊分组 + `ToolbarSpacer(.fixed)` |
| 浮动输入框 `composerBox` 与上方托盘（`isTucked`） | `ComposerView.swift` | **分离双层玻璃条（用户已确认方案 A）：** 去掉旧 `-18pt` 负间距压叠（`contextStripOverlap` 废弃不再压叠），`composerBox` 与上方托盘（`ComposerContextStrip` / 排队队列 / 信任提示）以 `6pt` 间距垂直排列于同一个 `GlassEffectContainer(spacing: 8)` 内；`composerBox` 使用 `.glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: ComposerMetrics.cornerRadius, style: .continuous))`，上方托盘使用独立圆角 `.piGlassSurface(in: RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: false, fallbackFill: AppTheme.composerContextFill, fallbackStroke: AppTheme.cardStroke)` | 两条分别回退为 `AppTheme.composerFill`（含 `composerTopHighlight` + `composerStroke` + `composerShadow`）与 `AppTheme.composerContextFill` + `cardStroke` | 零双重玻璃叠加；拖拽态在 `composerBox` 上叠加 `2pt` `Color.accentColor` 描边；完全保持 `boxHeight(forEditor:)` 与 `run-composer.sh` 源码断言通过 |
| Transcript 底部边缘 | `ConversationView.swift` / `SessionView.swift` | **工程决策：** 保留 `SessionView` 的 `.overlay { composerLayer }`、`bottomInset: composerHeight + 16` 与 `run-composer.sh` 全部不变式（保住新建对话从居中平滑落地到底部的动画与 `TranscriptBottomPositionKey` 锚定），不改用 `.safeAreaBar`；将旧硬不透明 `composerFade` 替换为轻量底边柔化渐变（仅在底部短带柔和过渡至 `backdrop.opacity(0.65)`，不遮死玻璃后的内容折射） | 恢复原 `backdrop.opacity(0) → backdrop` 实底保护渐变 | 零动画/滚底回归 |
| Jump-to-Latest 按钮 | `ConversationView.swift` | `.piGlassSurface(in: Capsule(), interactive: true, ...)` | `AppTheme.composerFill` + `cardStroke` | 悬浮在输入框上方 |
| Diff `commentPoolBar` | `DiffReviewView.swift` | 迁移为原生 `.safeAreaBar(edge: .bottom)`（仅在 `!controller.diffComments.isEmpty` 时渲染）+ Diff `ScrollView` 加 `.scrollEdgeEffectStyle(.soft, for: .bottom)`；卡片自身采用 `.piGlassSurface(in: RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: true, ...)` | `AppTheme.elevated` + `cardStroke` + `composerShadow` | 去掉旧手算 `contentBottomPadding: 68`，由 macOS 27 原生 safe area bar 与柔边管理 |
| 底部 Toast | `RootView.swift` | `.piGlassSurface(in: Capsule(), interactive: state.toastAction != nil, ...)` | `AppTheme.elevated` + `cardStroke` | 替代旧 `.regularMaterial` |
| 补全浮窗（`NSPanel`） | `ComposerCompletionPanelController.swift` | AppKit `NSGlassEffectView`（`style = .regular`, `cornerRadius = 12`, `effectIsInteractive = true`）包裹 `hostingView`；`ComposerSuggestionList(drawsBackground: false)` | `AppTheme.elevated` + `cardStroke`（检测 `NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency` 并监听变更通知） | 严禁叠加旧 `.regularMaterial`，确保单层干净玻璃 |
| Settings 侧边栏 | `SettingsView.swift` | macOS 27 `NavigationSplitView` 原生浮玻璃 | 系统自动回退 | 同系统设置观感 |
| MenuBarExtra 弹层 | `MenuBarPopoverView.swift` | macOS 27 `.menuBarExtraStyle(.window)` 原生玻璃弹层 | 系统自动回退 | 内部行保持清晰高对比 |
| **内容阅读与编辑区** | Transcript / `CodeEditorTabView` / `DiffReviewView` / `TerminalPanel` / `ChangesPane` / `ContextPane` / `PackagesView` | **严格保持不透明 `AppTheme.background`** | 同左 | **禁止套玻璃** |

---

### 5.4 原生独立 `Settings` 窗口（`⌘,`）

```text
┌──────────────────────────────────────────────────────────────────────┐
│ ● ● ●  [◧] │  Shortcuts                                              │
├────────────┼─────────────────────────────────────────────────────────┤
│ Personal   │  Global Shortcuts                                       │
│   ⚙ General│  ╭───────────────────────────────────────────────────╮  │
│   ✎ Composer│ │ Toggle PiCode Window       [ Record Shortcut  ]  │  │
│   ⌘ Shortcuts │ ───────────────────────────────────────────────── │  │
│            │  │ Quick New Chat             [ Record Shortcut  ]  │  │
│ Integrations  ╰───────────────────────────────────────────────────╯  │
│   📦 Pi    │                                                         │
│   🔑 Providers│  In-App Shortcuts                                    │
│            │  ╭───────────────────────────────────────────────────╮  │
│ Coding     │  │ New Session                                  ⌘N  │  │
│   💬 Sessions │ Command Palette                             ⇧⌘P  │  │
│            │  │ Focus Composer                               ⌘L  │  │
│ (Native    │  │ ...                                               │  │
│  Glass     │  ╰───────────────────────────────────────────────────╯  │
│  Sidebar)  │                                                         │
└────────────┴─────────────────────────────────────────────────────────┘
```

- **场景配置：** 在 `PiCodeApp.swift` 添加单实例 `Window("Settings", id: SettingsWindowScene.id)`（`.windowToolbarStyle(.unified)` + `.windowResizability(.contentMinSize)`），承载 `SettingsView(state: state)`，尺寸 `.frame(minWidth: 740, idealWidth: 820, minHeight: 520, idealHeight: 600)`，跟随 `state.preferences.appearance.colorScheme` 与 `state.preferences.effectiveLocale`。由 `CommandGroup(replacing: .appSettings)` 统一接管 `PiCode → Settings… (⌘,)`。
- **结构升级：**
  - `SettingsView` 由手写 `HStack(menu + divider + content)` 升级为原生 `NavigationSplitView`：
    - 侧边栏使用 `List(selection: $state.settingsTab)` + `.listStyle(.sidebar)` + `.navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 256)`，按 `SettingsTab.Group`（`Personal` / `Integrations` / `Coding`）分组渲染，自动获得 macOS 27 浮玻璃侧边栏。
    - 详情区移除旧固定 `LinearGradient` 悬浮大标题（`header` 与 `SettingsMetrics.headerHeight`），改用原生 `.navigationTitle(state.settingsTab.title)` 与 `.scrollEdgeEffectStyle(.soft, for: .top)`；当 `state.settingsTab == .pi && state.harnesses.descriptors.count > 1` 时，将 `UpdateAllHarnessesButton` 放进原生 `.toolbar`。
    - 卡片视觉延续并精修 `SettingsSection` / `SettingsRow` / `SettingsBlock`：保持 Luminare 式的克制层级（清晰圆角卡片、柔和 hairline 分隔、整齐对齐、充足留白），全部采用原生 SwiftUI 控件与 `AppTheme` token。
    - 移除 `.onExitCommand { state.isSettingsPresented = false }`（独立设置窗由系统原生 `⌘W` 关闭）。
- **新增配置项：**
  1. **`General` 标签新增 `Menu Bar` 分区：**
     - `Show PiCode in Menu Bar` 开关，绑定 `state.preferences.showMenuBarExtra`（`UserDefaults` key `"showMenuBarExtra"`，**默认 `true`**）。
     - 辅助说明：显示后台运行会话状态与快捷入口；关闭后可随时在此重新开启。
  2. **新增 `SettingsTab.shortcuts` 标签（`group: .personal`，图标 `command`）：**
     - `ShortcutsSettingsView` 位于 `PiCode/Features/Shortcuts/ShortcutsSettingsView.swift`（隔离 `import KeyboardShortcuts`）。
     - `Global Shortcuts` 卡片：
       - `Toggle PiCode Window`（说明：在任意应用中显示或隐藏 PiCode 主窗口）→ `KeyboardShortcuts.Recorder(for: .toggleMainWindow)`
       - `Quick New Chat`（说明：唤起主窗口、新建对话并聚焦输入框）→ `KeyboardShortcuts.Recorder(for: .quickNewChat)`
     - `In-App Shortcuts` 只读速查卡片：直接从 `PaletteCommand.allCases` 中筛选 `shortcutHint != nil` 的命令生成，按组展示标题与快捷键胶囊，避免文案与菜单漂移。

---

### 5.5 纯原生 `MenuBarExtra` 菜单栏常驻

```text
                         ╭────────────────────────────────────╮
                         │ PiCode                 2 running   │
                         ├────────────────────────────────────┤
                         │ NEEDS ATTENTION                    │
                         │  🟠 Fix OAuth redirect    Pie      │
                         │  🔵 Refactor Diff view    Pie      │
                         │                                    │
                         │ RUNNING                            │
                         │  ◌  Update stage 3 plan   pi-rs    │
                         │                                    │
                         │ RECENT                             │
                         │     Add project sheet     Pie      │
                         ├────────────────────────────────────┤
                         │ [ + New Chat ]     [ Hide PiCode ] │
                         │ Settings…                     Quit │
                         ╰────────────────────────────────────╯
                                  (Width: 320pt, Native Glass)
```

- **场景声明（`PiCodeApp.swift`）：**
  - 仅在 `let state` 非空时插入 `MenuBarExtra(isInserted: ...)`，`.menuBarExtraStyle(.window)`；在 macOS 27 自动获得原生 Liquid Glass 弹层容器。
- **纯模型投影（`PiCode/Models/MenuBarSummary.swift`，零第三方依赖，可单测）：**
  - 定义 `MenuBarSessionItem`（`controllerKey`, `title`, `projectName`, `attention: SessionAttention`, `isRunning: Bool`, `updatedAt: Date`, `isEphemeral: Bool`）与 `MenuBarSummary`（`attentionItems`, `runningItems`, `recentItems`, `attentionCount`, `runningCount`）。
  - 排序与截断纯函数 `MenuBarSummary.build(from:maxTotalItems:)`（默认 `maxTotalItems = 6`）：
    1. **Needs Attention**：筛选 `attention != .none` 的条目，按 `.needsInput` > `.failed` > `.unreadDone`、同级按 `updatedAt` 降序，**全部保留**（不因总数上限吞掉需要用户处理的会话）；
    2. **Running**：筛选 `isRunning && attention == .none` 的条目，按 `updatedAt` 降序，**全部保留**；
    3. **Recent**：若 `attentionItems.count + runningItems.count < maxTotalItems`，从剩余会话按 `updatedAt` 降序去重（按 `controllerKey`）补足至 `maxTotalItems` 条。
  - `AppState` 提供计算属性 `menuBarSummary: MenuBarSummary`（合并所有活跃内存 `controllers` 与 `projects` 索引中的最近会话，对未落盘 ephemeral 会话也正确展示）。
- **菜单栏图标（`label:`）：**
  - 单色 template 图标（严格遵循 macOS 菜单栏礼仪，不闪烁、不用刺眼背景色）：
    - `attentionCount > 0`：符号 + 紧凑数字（如 `attentionCount`）；
    - 否则 `runningCount > 0`：活动态符号（或运行数）；
    - 全部空闲：纯简洁图标，无数字。
- **弹层交互（`PiCode/Features/MenuBar/MenuBarPopoverView.swift`）：**
  - 宽度固定 `320pt`，列表区超出时可滚动（`maxHeight: 340`）。
  - 空态（尚无任何项目/会话时）：显示简洁提示 + `Open PiCode` 按钮。
  - 点击任意会话行：
    1. 关闭弹层（`@Environment(\.dismiss)`）；
    2. 调用 `state.sceneRouter.showMainWindow()`；
    3. `Task { await state.openSession(forControllerKey: item.controllerKey) }`（打开会话并自动清除该会话的未读注意力状态）。
  - 底部快捷区：
    - **New Chat**：关闭弹层 → `state.sceneRouter.showMainWindow()` → `state.hidePackages()` → `Task { await state.newChatInCurrentProject(); state.requestComposerFocus() }`（处于 `.starting`/`.needsPi` 时仅唤起主窗）。
    - **Show PiCode / Hide PiCode**：根据当前主窗是否激活可见动态切换文案，调用 `state.sceneRouter.toggleMainWindow()`。
    - **Settings…**：关闭弹层 → `state.openSettings(tab: state.settingsTab)`。
    - **Quit PiCode**：`NSApp.terminate(nil)`（经过 `applicationShouldTerminate` 的未保存文件安全守卫）。

---

### 5.6 全局快捷键（`sindresorhus/KeyboardShortcuts` 3.1.0+）

- **SPM 接入：** 在 `PiCode.xcodeproj/project.pbxproj` 添加 `https://github.com/sindresorhus/KeyboardShortcuts`（`upToNextMajorVersion` `3.1.0`），产品 `KeyboardShortcuts` 仅链接到 `PiCode` app target（以及需要测试时的 `PiCodeTests`）。
- **隔离目录：`PiCode/Features/Shortcuts/`**
  - `GlobalShortcutsManager.swift`：
    - 声明名称：
      ```swift
      extension KeyboardShortcuts.Name {
          static let toggleMainWindow = Self("toggleMainWindow") // initial: nil（默认不占用）
          static let quickNewChat = Self("quickNewChat")         // initial: nil（默认不占用）
      }
      ```
    - `@MainActor final class GlobalShortcutsManager`：在 `PiCodeApp.init()`（非 `isRunningUnitTests` 时）调用 `install(state:)`，使用 `KeyboardShortcuts.onKeyUp(for:)` 注册两个动作：
      - `.toggleMainWindow` → `state.sceneRouter.toggleMainWindow()`
      - `.quickNewChat` → 若 `state.phase.isReady`，则 `state.sceneRouter.showMainWindow()` + `state.hidePackages()` + `Task { await state.newChatInCurrentProject(); state.requestComposerFocus() }`；若非 `.ready`，仅唤起主窗让用户看到启动/安装指引。
  - `ShortcutsSettingsView.swift`：独立承载 Settings 中的 `Shortcuts` 标签页与 `KeyboardShortcuts.Recorder`。
- **聚焦健壮性：** `AppState.requestComposerFocus()` 在主窗已挂载时直接触发 `run(.focusComposer)`，同时置位 `pendingComposerFocus = true`；`RootView` 响应 `composerFocusTick` 消费该标记并在 `.onAppear` 补发一次，确保「主窗已关闭 → 按全局新建对话热键 → 重建主窗 → 光标精准落入 `STTextView`」全链路零丢失。

---

### 5.7 本地化、验证脚本与测试改造

1. **双语本地化（`Localizable.xcstrings`）：**
   - 覆盖所有新增/修改英文源字符串（`Shortcuts`、`Global Shortcuts`、`In-App Shortcuts`、`Toggle PiCode Window`、`Quick New Chat`、`Menu Bar`、`Show PiCode in Menu Bar`、`Needs Attention`、`Running`、`Recent`、`Show PiCode`、`Hide PiCode`、`Quit PiCode`、`Done` 等），确保 `python3 Tools/SmokeTest/verify-localization.py` 与 `Tools/SmokeTest/run-localization.sh` 零缺漏。
2. **侧边栏对齐测试更新（`Tools/SmokeTest/run-sidebar-align.sh` & `SidebarAlignTest.swift`）：**
   - **保留**：所有核心侧边栏视觉与结构断言（项目名与会话标题精确对齐 `≤ 0.5pt`、等行距 `≤ 1.5pt`、全列 regular 字重、无 `Section`、无多余 `Divider()`、注意力槽位优先级、静止态微元信息门控）。
   - **更新**：移除针对已废除 `.hiddenTitleBar` / `unifiedCompact` 自绘顶部搜索覆盖层的 `measureSearchRow`（`SidebarSearchDemo`）与 `SidebarStyle.titlebarRowCenter` 检查，改为验证新 `SidebarFooterBar` 挂载与原核心像素测量。
3. **新增阶段 3 核心验证（`Tools/SmokeTest/run-stage3-core.sh` + `PiCodeTests`）：**
   - 纯 Swift 单元测试验证：
     - `MenuBarSummary.build(...)` 的分组优先级（`.needsInput > .failed > .unreadDone`）、Running 独立分组、Recent 去重截断与空态、图标计数计算；
     - `PreferencesStore.showMenuBarExtra` 默认 `true` 与读写持久化；
     - `AppState.maxInspectorWidth` 更新后公式（无 `AppRail` / `cardInset`）与 `requestSplitDiffRoom` 边界。
   - 静态架构守卫检查：
     - 确认 `import KeyboardShortcuts` 仅出现在 `PiCode/Features/Shortcuts/` 与 `PiCode/PiCodeApp.swift`，未泄漏至 `Models/`、`Harness/`、`Services/`、`Shared/`、`App/AppState.swift`；
     - 确认已彻底清除 `WindowVibrancy`、`TitlebarDragNSView`、`AppRail`、`isSettingsPresented` 残留；
     - 确认 SwiftUI 与 AppKit 玻璃层均包含 `accessibilityReduceTransparency` / `accessibilityDisplayShouldReduceTransparency` 回退分支；
     - 确认内容阅读区继续保留 `AppTheme.background` 不透明背景。
4. **全量回归：**
   - `Tools/SmokeTest/run-stage3-core.sh`
   - `Tools/SmokeTest/run-stage2-core.sh`
   - `Tools/SmokeTest/run-project-creation.sh`
   - `Tools/SmokeTest/run-sidebar-align.sh`
   - `Tools/SmokeTest/run-composer.sh`
   - `Tools/SmokeTest/run-localization.sh`
   - `python3 Tools/SmokeTest/verify-localization.py`
   - `xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation`
   - Debug 与 Release `xcodebuild ... -skipPackagePluginValidation build`

---

## 6. 留给实现者自行决定的细节（What's Left to the Builder）

以下实现细节不影响产品边界与外观语言，实现者可按现场效果自主敲定：
- 悬浮玻璃卡片的细微圆角值（例如 `commentPoolBar` 取 `12pt` 或 `14pt`、补全浮窗取 `10pt` 或 `12pt`）与行内 padding 微调；
- `MenuBarExtra` 单色 SF Symbol 具体选型（如 `terminal`、`chevron.left.forwardslash.chevron.right` 或自定义单色 template glyph，需在亮/暗菜单栏下均清晰锐利）；
- `SidebarFooterBar` 内部按钮 hover 态微调与 `UpdateButton` 尺寸微调；
- `.inspectorColumnWidth` 在已展开状态下若不响应 `ideal` 动态变化时的具体标准 AppKit `NSSplitView` 宽度同步实现（前提：零私有 API 且不锁死用户手动拖窄）；
- `ShortcutsSettingsView` 中 `In-App Shortcuts` 参考列表的具体分组排序与快捷键胶囊排版；
- `run-stage3-core.sh` 与 `PiCodeTests` 之间单元测试的具体拆分方式（确保两种测试路径都能跑通且无需人工 GUI 干预）。

---

## 7. 我们的工程决策清单（Our Engineering Calls）

以下细节在未逐一打扰用户的情况下已先给出合理工程决策，供审阅时按需调整：
1. **主窗口与设置窗口均采用单实例 `Window` 场景**（主窗 `id: "main"`、设置窗 `id: "settings"` 并由 `CommandGroup(replacing: .appSettings)` 接管 `⌘,`）：避免菜单栏/全局快捷键重复开窗争抢单一 `AppState`，同时彻底规避 SwiftUI 字面 `Settings` 场景对可缩放 `NavigationSplitView` 与统一工具栏的限制，并把 `AppSceneRouter` 简化为单一 `openWindow(id:)` 通道。
2. **Transcript 保留 `.overlay { composerLayer }`，Diff `commentPoolBar` 采用原生 `.safeAreaBar(edge: .bottom)`**：`SessionView` 保持 `.overlay` + 轻量底边柔化渐变，完整保住空会话居中落地动画、`TranscriptBottomPositionKey` 锚定逻辑与 `run-composer.sh`；`DiffReviewView` 无落地动画限制，迁移为 `.safeAreaBar(edge: .bottom)` + `.scrollEdgeEffectStyle(.soft, for: .bottom)`。
3. **菜单栏常驻默认开启**（`showMenuBarExtra = true`），可在 Settings → General → Menu Bar 一键关闭；应用保持标准 Dock + 菜单栏形态（不隐藏 Dock 图标）。
4. **全局快捷键默认不预绑定（`initial: nil`）**，防止抢占 Raycast / Alfred / 输入法 / IDE 现有热键；用户在 Settings → Shortcuts 一键录制生效。
5. **`Settings` 新增独立 `Shortcuts` 页**（位于 Personal 分组下，含全局热键录制与应用内快捷键速查），`Menu Bar` 开关归入 `General` 页。
6. **原生 `.toolbar` 采用 `.unified` 风格与语义双胶囊分组**：左侧 `[Back | Forward]`，右侧 `[SessionHeaderMenu]` + 固定间隔 + `[Notifications | Inspector]`。
7. **`MenuBarExtra` 弹层在无运行/待关注会话时仍展示最多 6 条最近会话**，避免平时点开是一片空白。

---

## 8. 完成标准（Definition of Done）

- [ ] 主窗口已完全切换为 `Window` + `NavigationSplitView` + 原生 `.toolbar` + `.inspector(isPresented:)`；`AppRail`、`WindowVibrancy`、`TitlebarDragNSView`、`WindowChromeMetrics`、`settingsCard` 已彻底清除。
- [ ] `Packages`、`More`、`UpdateButton`、`Settings` 在侧边栏底部 footer 完整可用；`PackagesView` 标题与刷新/返回操作融入原生工具栏。
- [ ] Composer、Jump-to-Latest、Diff `commentPoolBar`、Toast、AppKit 补全浮窗全部升级为 macOS 27 Liquid Glass，且开启系统 **减少透明度** 后均干净回退为高对比实体表面；内容阅读/编辑/终端区保持不透明高对比。
- [ ] `⌘,` 及所有入口均打开独立原生 `Settings` 窗口（含浮玻璃侧边栏、General → Menu Bar 开关、新增 `Shortcuts` 标签与可录制的全局热键）。
- [ ] `MenuBarExtra` 随开关实时显示/隐藏，准确展示 Needs Attention / Running / Recent 会话，点击任一行可从后台或主窗关闭状态唤起主窗并精准跳转会话。
- [ ] 两个全局快捷键（显示/隐藏主窗、快速新建对话并聚焦输入框）在主窗前台、后台、最小化及已关闭状态下均可靠工作。
- [ ] `KeyboardShortcuts` 严格隔离在 `Features/Shortcuts/` 与 `PiCodeApp.swift`，未污染任何独立 `swiftc` 层。
- [ ] `Localizable.xcstrings` `en` + `zh-Hans` 完整无缺漏，全部 smoke tests、XCTests 及 Debug / Release 构建全绿。
