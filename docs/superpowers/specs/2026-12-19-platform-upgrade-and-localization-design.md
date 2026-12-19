# PiCode 平台升级（macOS 27 / Swift 6）与多语言支持设计文档

- **日期**：2026-12-19
- **状态**：Approved（已确认，按方案 A 推进）
- **范围**：
  1. 平台与语言基线升级：`MACOSX_DEPLOYMENT_TARGET = 27.0`、`SWIFT_VERSION = 6.0`（Xcode 27.3 / Swift 6.4.4）及配套代码/测试脚本适配。
  2. 多语言本地化支持：基于 `Localizable.xcstrings` 提供 English (`en`) 与简体中文 (`zh-Hans`)，并在设置页内置应用内即时语言切换。

---

## 1. 意图与背景

PiCode 当前工程停留在 `MACOSX_DEPLOYMENT_TARGET = 14.0` 与 `SWIFT_VERSION = 5.0`，且全库所有用户界面文案均为硬编码英文。

本项目目前仅作为用户本机最新系统环境（macOS 27.3 / Xcode 27.3 / Swift 6.4.4）下的个人开发项目，不需要向下兼容旧版 macOS。因此可以：
- 直接将工程与冒烟测试基线升级到最新平台与 Swift 6 严格并发模式，消除历史兼容负担和编译器告警；
- 在升级后的纯净基线上引入原生多语言能力（中/英），并支持在应用设置页内不中断当前运行中的 Agent 会话进程即可即时切换语言。

---

## 2. 目标、非目标与反目标

### 目标（Goals）
1. **最新平台与语言基线**：
   - Xcode 工程的 Debug 与 Release 配置均切换为 `MACOSX_DEPLOYMENT_TARGET = 27.0` 与 `SWIFT_VERSION = 6.0`。
   - `Tools/SmokeTest/` 下全部 12 个脚本同步升级 target 与 `-swift-version 6`。
   - 清理升级后产生的所有 Swift 6 并发错误/告警以及 macOS 26+ API 废弃告警，实现零 error、零自身代码 warning 编译通过。
2. **原生多语言支持（`en` + `zh-Hans`）**：
   - 使用苹果原生 String Catalog（`PiCode/Localizable.xcstrings`）作为唯一翻译数据源，`en` 为开发源语言，`zh-Hans` 为完整简体中文翻译。
   - 完整覆盖所有应用自身文案：菜单栏、侧边栏、新项目/会话弹窗、对话区状态与折叠标签、悬浮输入框与选择器、右侧 Inspector 头部与空态、命令面板、设置页全部 6 个标签页、包管理页、项目信任提示、错误提示（`LocalizedError`）与相对时间/数量格式文案。
3. **应用内即时语言切换**：
   - 在 `Settings → General` 增加「Language / 语言」下拉选择器，提供 **跟随系统（System）**、**English**、**简体中文** 三个选项。
   - 切换后窗口内所有 SwiftUI 视图、菜单栏自定义命令、命令面板、设置页和格式化文案**立即切换**，无需重启应用，也不中断任何运行中的 Agent 子进程或重置窗口状态（侧边栏宽度、Inspector 开关、打开的会话等）。
   - 同时同步 `UserDefaults` 的 `AppleLanguages`，确保下次启动时系统原生控件（如 `NSOpenPanel` 按钮）也保持一致。

### 非目标（Non-goals）
- 不兼容 macOS 14 / 15 / 26 等旧系统版本。
- 不借机重写现有并发架构（例如不全局开启 `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`，保持现有各服务层的线程模型与 `PiSessionController` 状态机）。
- 不引入第三方国际化框架或任何 SwiftPM 依赖（维持零外部依赖）。
- 不翻译以下非应用自身内容：
  - Harness 原生输出内容（对话正文、思维链、终端输出、工具原始 JSON/stdout/stderr、扩展弹窗由外部扩展传入的动态文本）；
  - 专有品牌名与标识符（`Pi`、`Oh My Pi`、`Claude Code`、`Codex`、`OpenCode`、`Muse Code`、`DeepSeek Harness`、`Pie`、`PiCode`、模型 ID、Provider 标识、文件路径、Git 分支名、快捷键符号如 `⌘N`）；
  - 历史文档（`PROCESS.md`、`IMPLEMENTATION.md`、`TODO.md`）与 `DebugSnapshot`/`DebugRenderBench`/`DebugScrollBench` 内部调试日志。
- **本次不做历史内存文本追溯重译**（默认决策）：已经生成并存放在内存状态中的历史事件文本（如已显示的 `errorBanner`、历史 `ActivityEntry`、既有 `TranscriptItem` 系统/错误行、历史通知文本）保留产生时的语言，不为此重构会话与事件模型层；所有实时视图、计算属性标签、菜单、格式化器以及切换后新产生的错误/通知均即时切换。
- **不顺带全面翻修上游已失效的旧冒烟脚本**（默认决策）：`Tools/SmokeTest/` 中部分脚本在上游已存在历史漂移（如 `run-providers.sh` 硬编码作者本机路径、`run-composer.sh` 检查已重命名的旧符号、依赖本机 `pi` 与会话目录等），本次只统一升级全部 12 个脚本的 target/Swift 版本参数，并修复自包含 CLI 测试使其通过。
- 本次不包含除 `en`、`zh-Hans` 以外的其他语种翻译，也不包含 macOS 26/27 新视觉样式（如 Liquid Glass）改造。

### 反目标（Anti-goals）
以下情况即使能编译通过，也视为失败：
- 切换语言时使用根视图 `.id(language)` 强制重建，导致正在运行的会话状态丢失、设置页被关闭、侧边栏/Inspector 宽度重置或 `.task` 重跑。
- 开启 `STRING_CATALOG_GENERATE_SYMBOLS = YES` 并在 `Models/`、`Services/`、`Shared/` 中引用生成符号，导致 `Tools/SmokeTest/` 的纯 `swiftc` 脚本无法编译。
- 中文模式下命令面板只能搜中文不能搜英文原命令名（或切换语言后部分自定义封装组件如 `SettingsRow`/`SettingsSection`/`BannerView`/`StatusPill` 仍滞留在旧语言）。
- 切换为中文重启后，再切回「跟随系统」时因进程启动时读取过 `AppleLanguages` 而无法立即恢复到真实系统语言。
- 破坏用户本地 `PiCode.xcodeproj/project.pbxproj` 中已有的 `DEVELOPMENT_TEAM = 86R6A58X39` 配置。

---

## 3. 约束与项目现状

1. **工具链环境**：macOS 27.3、Xcode 27.3、Swift 6.4.4（`MacOSX27.3.sdk`）。
2. **文件同步机制**：工程使用 `PBXFileSystemSynchronizedRootGroup` 管理 `PiCode/` 目录，新建 `PiCode/Localizable.xcstrings` 及 `PiCode/Shared/Utilities/Localization.swift` 等文件会自动纳入 target，无需手动维护文件引用列表。
3. **已有本地化编译选项**：`LOCALIZATION_PREFERS_STRING_CATALOGS = YES`、`SWIFT_EMIT_LOC_STRINGS = YES`、`knownRegions = (en, Base, "zh-Hans")` 均已就绪。
4. **独立 `swiftc` 冒烟测试**：`Tools/SmokeTest/` 下 12 个脚本直接调用 `swiftc` 编译 `PiCode/Models`、`PiCode/Services`、`PiCode/Shared`（以及部分 `Tools/SmokeTest/*.swift`），不经过 Xcode build system。因此 `Models` / `Services` / `Shared` 中的本地化 API 必须仅依赖 Foundation 标准库，且在无 `.loctable` 资源束的命令行进程中能自然回退到英文源文案。
5. **跨线程与 Swift 6 严格并发**：`LocalizedError.errorDescription`、`Format.*` 等属性/方法是 `nonisolated` 的，可能从任意线程调用；而 `PreferencesStore` 是 `@MainActor` 的 `@Observable` 对象。语言状态必须具备线程安全读取机制。

---

## 4. 方案对比与选型（Approaches）

### 第一部分：平台与 Swift 6 升级
只有一条清晰路径：直接将项目和冒烟脚本升级到 `macOS 27.0` + `Swift 6.0`，并精准修复编译器指出的并发与废弃 API 问题。不采用开启全项目默认 MainActor 隔离的激进方案，因为现有服务层（`PiProcess`、`PiRPCClient`、`SessionCatalogDatabase` 等）已通过显式锁/串行队列正确管理后台 I/O。

### 第二部分：多语言与设置页内切换
排除了自研 JSON/字典翻译表（放弃原生 String Catalog 抽取与复数工具链）和依赖 `STRING_CATALOG_GENERATE_SYMBOLS`（破坏 `Tools/SmokeTest` 的纯 `swiftc` 编译）。在剩余两个可行方案中对比如下：

| 维度 | 方案 A：String Catalog + 应用内即时热切换（**已选定**） | 方案 B：String Catalog + `AppleLanguages` 重启生效 |
| --- | --- | --- |
| 数据源 | `PiCode/Localizable.xcstrings`（`en` + `zh-Hans`） | 同左 |
| 切换体验 | Settings 切换后**立刻生效**，不中断正在运行的 Agent 子进程，调试双语 UI 流畅 | 需点击重启按钮后生效，会中断当前活跃会话子进程 |
| 代码复杂度 | 需引入约几十行的 `L10n` 薄封装（基于 `LocalizedStringResource` + 选定 `Locale`）供非 SwiftUI 字符串使用 | 零自定义封装，全库直接用原生字面量与 `String(localized:)` |
| 原生一致度 | 业务 UI、自定义菜单、弹窗标题即时切换；仅极少数系统内部按钮（如 `NSOpenPanel` 的“打开/取消”）下次启动生效（因同步写入了 `AppleLanguages`） | 重启后全栈 100% 一致 |

**用户决策**：选定 **方案 A**。理由是 coding agent 客户端经常承载长时运行的子进程，不重启即可切换语言在日常使用和本地双语开发调试中体验明显更好；同时基于 `LocalizedStringResource` 实现 `L10n` 可保留 Xcode 自动抽取、字符串插值、复数规则以及纯 `swiftc` 兼容性。

---

## 5. 详细设计

### 阶段一：平台与 Swift 6 升级

执行顺序上**先完成并验证阶段一**，再进入阶段二。

#### 5.1 工程与测试脚本配置
- `PiCode.xcodeproj/project.pbxproj`：
  - Project 级 Debug/Release：`MACOSX_DEPLOYMENT_TARGET = 27.0`；更新 `LastSwiftUpdateCheck` / `LastUpgradeCheck` 为当前 Xcode 27 版本标记（保留现有 `DEVELOPMENT_TEAM = 86R6A58X39` 与 `knownRegions`）。
  - Target 级 Debug/Release：`SWIFT_VERSION = 6.0`；保持 `LOCALIZATION_PREFERS_STRING_CATALOGS = YES`、`SWIFT_EMIT_LOC_STRINGS = YES`、`STRING_CATALOG_GENERATE_SYMBOLS = NO`。
- `Tools/SmokeTest/run*.sh`（全部 12 个脚本）：
  - 将 `-target arm64-apple-macos14.0` / `-target "$(uname -m)-apple-macos14.0"` 统一更新为 `-target "$(uname -m)-apple-macos27.0"`，将 `-swift-version 5` 更新为 `-swift-version 6`。
  - **自包含 CLI 测试修复**（默认决策）：`Models`/`Services` 已直接引用 `PiCode/Harness/` 类型，因此给自包含、不依赖外部 `pi` 二进制或本地会话数据的 CLI 脚本（`run-json.sh`、`run-title.sh`）补上 `"$APP/Harness"` 源码目录，使其在 Swift 6 + macOS 27.0 下真实可编译并执行通过；其余依赖外部环境或上游已失效断言的脚本仅更新编译标志，不做大范围翻修。

#### 5.2 Swift 6 严格并发修复（实测 5 个文件 + 若干告警）
1. `PiCode/Harness/HarnessInstallService.swift`：
   - 将局部可变 `var buffer = Data()` + `NSLock` 封装为 `Sendable` 状态容器（使用 `Synchronization.Mutex<Data>`，macOS 15+ 标准库内置，或小型 `final class LineBuffer: @unchecked Sendable`），消除并发闭包捕获可变 `var` 错误。
2. `PiCode/Shared/Text/RenderCache.swift` 与 `PiCode/Shared/Text/Markdown.swift`：
   - `RenderCache<Value>` 内部基于线程安全的 `NSCache`，约束 `where Value: Sendable` 并标记 `@unchecked Sendable`（确认 `MarkdownBlock` 与 `AttributedString` 等缓存值满足 `Sendable`），消除 `static let cache` 并发安全错误。
3. `PiCode/App/DebugRenderBench.swift`：
   - 替换 `async` 上下文中禁止调用的 `RunLoop.main.run(mode: .default, before: Date())`（改为在同步非 async 辅助函数中调用或使用 `Task.yield()` / AppKit 刷新周期，保留基准测试原有行为）。
4. `PiCode/Services/WorkspaceLauncher.swift`：
   - `chooseDirectory`、`chooseSaveLocation`（以及仅在主线程调用的 AppKit UI 面板方法）标注 `@MainActor`，消除非隔离上下文访问 `NSOpenPanel`/`NSSavePanel` 告警。
5. `PiCode/Services/PiDiscoveryService.swift`：
   - 将并发读取 `stdout` / `stderr` 两个 `Data` 变量改为通过 `Mutex<Data>` 或独立并发盒子收集，消除并发写入捕获 `var` 告警。
6. 其余编译器告警清理：
   - `ClaudeCodeRuntime`、`CodexRuntime`、`DeepSeekRuntime`（及检查 `MuseRuntime`、`OpenCodeRuntime`）补全显式 `@unchecked Sendable` 声明；
   - `AppState.swift` 第 358 行将 `nonisolated(unsafe)` 调整为符合 Swift 6.4 要求的写法；
   - `SessionCatalogDatabase.swift` 第 165 行清理未使用绑定告警。

#### 5.3 macOS 26+ 废弃 API 清理（实测 3 个文件）
- `PiCode/Features/Conversation/InlineCodeText.swift`、`PiCode/Features/Sidebar/SidebarHeader.swift`、`PiCode/Features/Root/SetupViews.swift`：
  - 将已废弃的 `Text + Text` 拼接统一替换为 SwiftUI `Text` 字符串插值（例如 `Text("\(left)\(right)")`）。
  - 特别是 `SetupViews.swift` 中 `BuildPromptHero` 改为 `Text("What should we build in \(styledProject)?")`，同时为阶段二的整句本地化铺平道路。

---

### 阶段二：多语言支持与即时热切换

#### 5.4 语言模型与线程安全状态（`PiCode/Shared/Utilities/Localization.swift`）
1. **`AppLanguage` 枚举**（`String, CaseIterable, Identifiable, Codable, Sendable`）：
   - `.system`（持久化值 `"system"`）
   - `.english`（持久化值 `"en"`）
   - `.simplifiedChinese`（持久化值 `"zh-Hans"`）
   - 显示名称策略：
     - `.system` 随当前界面语言本地化（英文显示 `"System"`，中文显示 `"跟随系统"`）；
     - `.english` 固定显示原生名 `"English"`，`.simplifiedChinese` 固定显示原生名 `"简体中文"`（确保用户在陌生语言下也能一眼切回自己认识的语言）。
2. **`AppLocalization` 线程安全运行时状态**：
   - 使用 `Synchronization.Mutex<AppLanguage>` 保存当前语言选择，支持从任意线程（包括 `nonisolated` 的 `LocalizedError` 和 `Format`）零竞态读取。
   - **解析真实系统语言**：当 `language == .system` 时，读取 `UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]` 的首个语言来构造 `Locale`（若不可用则回退 `Locale.autoupdatingCurrent`），避免进程内先切换过中文重启后再切回「跟随系统」时被旧的进程级 `AppleLanguages` 锁死。
   - 提供 `effectiveLocale: Locale` 计算属性与同步方法 `apply(_ language: AppLanguage, to defaults: UserDefaults)`：
     - 更新 `Mutex` 中的当前语言；
     - 写入应用偏好键 `picode.language`；
     - 同步 `defaults.set([code], forKey: "AppleLanguages")`（`.system` 时 `removeObject(forKey: "AppleLanguages")`）。
3. **统一非 SwiftUI 本地化入口 `L10n`**：
   - 提供 `L10n.string(_ keyAndValue: String.LocalizationValue, table: String? = nil, comment: StaticString? = nil) -> String`（内部构造 `LocalizedStringResource(keyAndValue, table: table, locale: AppLocalization.effectiveLocale, bundle: .main)` 并调用 `String(localized:)`），以及 `L10n.string(_ resource: LocalizedStringResource) -> String`。
   - 设计依据：
     - 接受 `String.LocalizationValue` / `LocalizedStringResource`，可直接配合 Xcode `SWIFT_EMIT_LOC_STRINGS = YES` 自动抽取源文案并完整支持 Swift 字符串插值与复数；
     - 在已编译的 `.app` 中自动从 `Localizable.loctable` 按指定 `locale` 取对应语言；
     - 在 `Tools/SmokeTest/` 的纯 `swiftc` 可执行文件中无资源束时自动返回英文默认值，零崩溃、零额外依赖。

#### 5.5 偏好存储与即时刷新机制
- `PreferencesStore`：
  - 新增 `@Observable` 属性 `var language: AppLanguage`（初始化时从 `UserDefaults` 读取并同步写入 `AppLocalization`；修改时同步更新 `AppLocalization` 与 `AppleLanguages` 并持久化）。
  - 提供便捷只读属性 `var effectiveLocale: Locale`（读取 `language` 以建立 Observation 依赖，返回对应 `Locale`）。
- **无破坏的 SwiftUI 即时刷新**：
  - `PiCodeApp.swift`：
    - 在 `WindowGroup` 的 `RootView(state: state)` 上注入 `.environment(\.locale, state.preferences.effectiveLocale)`。**严禁**对 `RootView` 施加 `.id(state.preferences.language)`，以保护所有视图 `@State`、窗口布局、设置页位置和活跃会话。
    - `PiCodeCommands` 在 `body` 顶部读取 `let _ = state.preferences.language` 建立 Observation 订阅，菜单标题（`"Session"`、`"Agent"` 及各 `PaletteCommand.title`）均通过 `L10n` 返回，实现菜单栏实时切换。
  - `SettingsView.swift`（`GeneralSettings`）：
    - 在首个 Section（`Appearance` / `外观` 或顶部 `General` 分组中）新增「Language / 语言」行，使用现有 `Dropdown` 控件绑定 `state.preferences.language`。
    - 紧接 `Appearance` 之下即可，无需新增独立 tab。
  - **确保返回 `String` 的数据在视图内实时响应**：
    - `PaletteCommand`、`SettingsTab`、`SettingsTab.Group`、`PreferencesStore.Appearance`、`PreferencesStore.SendKey`、`HarnessDescriptor`（tagline / supportNote）等：其展示文案通过 `L10n.string(...)` 动态计算（绝不用 `static let` 缓存已翻译结果）。
    - 自定义 SwiftUI 组件（`SettingsSection`、`SettingsLabel`、`SettingsRow`、`BannerView`、`StatusPill`、`CopyButton` 等）：支持 `LocalizedStringKey` 初始化器（并保留带 `verbatim:` 标签的重载给路径、项目名、动态日志等不翻译文本），让调用侧的字面量天然随 `@Environment(\.locale)` 自动刷新且被 Xcode 自动抽取。
    - `CommandPaletteView`：命令过滤同时匹配本地化后的 `title`/`group.label` 与英文原名（如在中文模式下输入 `"compact"` 或 `"压缩"` 均可命中「压缩上下文」）。
    - `Formatters.swift`：对 `relativeTime`、`dayHeading`、`clockTime`、`lineCount`、`duration`（仅在需要人类词时，如 `dayHeading` 的“今天/昨天/未知”、`relativeTime` 的“刚刚/昨天/x秒前/x分钟前”、`lineCount` 的“x 行”）使用 `AppLocalization.effectiveLocale` 与 `L10n.string(...)`；`messageTime`、`cost`、`tokens`、`signed`、`percent` 保持紧凑技术格式。
  - **热切换边界**（默认决策）：切换语言时，所有正在渲染的 SwiftUI 视图、菜单栏命令、命令面板、设置页、计算属性标签、格式化器以及此后新产生的报错/Toast/活动记录均立即使用新语言；切换之前已经写入内存状态的历史 `String`（如 `AppState.errorBanner`、`PiSessionController.lastError`、`ConnectionState.failed` / `.disconnected` 原因、历史 `ActivityEntry`、历史 `ExtensionNotification` 与已构建的 `TranscriptItem` 系统/错误行）保留原语言，不重构底层状态模型。

#### 5.6 翻译文件与文案规范（`PiCode/Localizable.xcstrings`）
- 文件位置：`PiCode/Localizable.xcstrings`（`sourceLanguage: "en"`，`version: "1.0"`）。
- 全量覆盖清单（规划与实现阶段逐目录盘点）：
  1. `PiCode/PiCodeApp.swift`、`PiCode/App/PaletteCommand.swift`、`PiCode/App/AppState.swift`（toast / 错误横幅 / 菜单）
  2. `PiCode/Features/Root/`（`AppRail`、`RootView`、`SessionHeaderMenu`、`NewProjectSheet`、`SetupViews`）
  3. `PiCode/Features/Sidebar/`（`SidebarHeader`、`SidebarView`、`SidebarRowMenus`）
  4. `PiCode/Features/Session/`（`SessionView`、`PiSessionController` 状态/通知/分支文案、`TerminalPanel`、`TranscriptBuilder`、`TranscriptExporter`）
  5. `PiCode/Features/Conversation/`（`ConversationView`、`ToolGroupView`、`ToolCallCard`、`ActionContent`、`UserMessageEditor`、`TranscriptRows` 等）
  6. `PiCode/Features/Composer/`（`ComposerView`、`ComposerModelPicker`、`ComposerReasoningSlider`、`ComposerContextStrip`、`ContextPickerPopover`、`TrustViews`）
  7. `PiCode/Features/Inspector/`（`InspectorView`、`InspectorPanes`、`InspectorArtifactRendering`、`InspectorArtifactTypes`）
  8. `PiCode/Features/Palette/`（`CommandPaletteView`、`Sheets`）
  9. `PiCode/Features/Settings/`（`SettingsView`、`SettingsComponents`、`HarnessesSettingsView`、`ProvidersSettingsView`、`HarnessAPISettingsView`、`LocalHarnessAccountSettingsView`）
  10. `PiCode/Features/Packages/`、`PiCode/Features/Extension/`、`PiCode/Features/Shared/`
  11. `PiCode/Harness/` 与 `PiCode/Services/` 与 `PiCode/Models/` 中的用户可见错误提示（`LocalizedError`）和 Harness 描述文案。
- **中文术语风格约定**（保持开发者工具自然语感，不生硬机翻）：
  - **`Harness` 保留英文 `Harness`**（默认决策）：与 `Git`、`CLI`、`MCP` 同理，在中文文案中直接使用 `Harness`（如“管理 Harness…”、“切换 Harness”、“未检测到已安装的 Harness”），避免“运行器”生硬或“运行环境”与 Node/Python 混淆，也更贴合 256pt 设置侧栏和下拉按钮宽度。
  - 核心术语统一译法：`Session` → `会话`；`Chat` → `对话`；`Project` → `项目`；`Inspector` → `检查器`；`Sidebar` → `侧边栏`；`Composer` → `输入框`；`Provider` → `服务商`；`Thinking level` → `思考深度`；`Compact context` → `压缩上下文`；`Fork` → `分叉`；`Clone` → `克隆`；`Steer` → `中途引导`；`Follow-up` → `排队追问`；`Prompt` → `提示词`。
  - 所有带变量的文案使用完整句式插值，不做英文词序硬拼接。
  - 验证 `Localizable.xcstrings` 中每个需翻译条目在 `zh-Hans` 下均为 `translated` 状态（明确标注无需翻译的技术符号/纯占位符条目为 `shouldTranslate: false`）。

---

## 6. 验证策略

1. **阶段一验收**：
   - `xcodebuild -project PiCode.xcodeproj -scheme PiCode -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build` 零错误、零 Swift 代码告警。
   - `Release` 配置同样编译通过。
   - 运行自包含、无外部依赖的 CLI 冒烟测试脚本（`Tools/SmokeTest/run-json.sh`、`Tools/SmokeTest/run-title.sh`）均能在 Swift 6 + macOS 27.0 下通过编译与执行。
2. **阶段二验收**：
   - Debug / Release 构建成功，产物 `Pie.app/Contents/Resources/Localizable.loctable` 生成且包含 `en` 与 `zh-Hans`。
   - 校验脚本检查 `Localizable.xcstrings`：JSON 合法、所有 `shouldTranslate != false` 条目均具备非空 `zh-Hans` 译文，无残留硬编码高频界面文案。
   - 新增并运行 `Tools/SmokeTest/run-localization.sh`，在 Swift 6 + macOS 27.0 下验证 `AppLocalization` / `L10n` 的 `en` / `zh-Hans` / `system` 切换、`NSGlobalDomain` 回退逻辑以及多线程并发读取安全。
   - 确认所有阶段一通过的自包含 CLI 冒烟测试继续通过；手动或自动化启动构建产物验证在 Settings → General 切换 `跟随系统 / English / 简体中文` 时，侧边栏、主对话区、输入框、设置页、命令面板、菜单栏均立即切换且不重置窗口状态。

---

## 7. 留给实施阶段决定的细节（Builder Discretion）

以下实现细节可在编写实施计划与编码时按代码上下文自行合理决策：
- `HarnessInstallService`、`PiDiscoveryService` 具体采用 `Synchronization.Mutex` 还是轻量 `@unchecked Sendable` 内部类封装。
- `DebugRenderBench.swift` 替换 `RunLoop.main.run` 的具体非异步包装形式。
- 各个视图内部局部辅助文案的精确 key 切分与注释（`comment`）编写。
- `SettingsRow` / `SettingsSection` / `BannerView` / `StatusPill` 的重载签名细节（确保所有现有调用点平滑迁移，且不会误把文件路径/项目名当作 localization key 查表）。
- 阶段二大批量文案提取与翻译的模块拆分批次顺序。
