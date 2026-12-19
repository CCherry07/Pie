# Pie（PiCode）面向 `pi-rs` 的 macOS 工作台重构 — 阶段 1 设计文档

- **日期**：2026-12-19
- **状态**：Approved（已确认，进入阶段 1 实施计划拆解）
- **总体路线**：方案 C（三阶段演进）中的 **阶段 1（单运行时收口 + `pi-rs` 一等适配 + `STTextView` 重度 Composer）**
  - **阶段 1（本文档范围）**：移除 6 个非 Pi 具体 Harness 实现（保留可扩展接口）、将 `.pi` 彻底收口为 `pi-rs` 专属一等适配、合并单运行时设置页与新建项目流、接入 `STTextView` 重构重度 Composer 与全链路冒烟测试。
  - **阶段 2（后续独立设计）**：中栏 Markdown 渲染引擎升级（默认 `gonzalezreal/textual`，保留 `picode://` 跳转与折叠代码块）+ 右栏升级为多 Tab 工作区（`CodeEditSourceEditor` 可编辑代码/Diff + `SwiftTerm` 真实本地 PTY 终端）。
  - **阶段 3（后续独立设计）**：macOS 桌面级原生质感增强（`KeyboardShortcuts` 全局快捷键、`MenuBarExtraAccess` 菜单栏常驻、参考 `Luminare` 分层半透明语言结合 macOS 27 原生材质抛光设置页与浮窗）。

---

## 1. 意图与背景

当前工作区 `Pie`（`PiCode`）已经具备一套纯原生 SwiftUI / AppKit 的 macOS 三栏桌面工作台骨架（Swift 6.0 / macOS 27.0，含中英双语即时切换），但其运行时与交互层存在三个核心缺口：

1. **多 Harness 历史包袱**：代码里内置了 7 个编码 Agent Harness（`Pi`、`Oh My Pi`、`DeepSeek Harness`、`Claude Code`、`Codex`、`OpenCode`、`Muse Code`）的适配器、独立 Provider 发现、会话扫描与切换 UI。当前目标是优先围绕本地 `pi-rs` 的 RPC 协议打造纯粹稳定的原生客户端，同时仅保留可扩展接口以便未来接入其他 Harness。
2. **`pi-rs` 协议、文件锁与存储边界错配**：本机 `/Users/bytedance/.local/bin/pi` 已软链至 `pi-rs`（`pi 1.0.2`），其实现了 33/33 条与 Pi 对齐的 `--mode rpc` 命令，但在以下底层契约上与旧版 Node Pi 存在实质冲突：
   - `trust.json.lock`：`pi-rs` 使用 `flock()` 锁普通文件，而 `Pie` 现行 `mkdir` 目录锁会与其死锁 15 秒并造成 `EISDIR`；
   - 环境变量：`pi-rs` 仅认 `PI_AGENT_DIR` / `--agent-dir` / `--session-dir` 与 `settings.json` 中的 `sessionDir`，不认旧版 `PI_CODING_AGENT_*`；
   - CLI 参数：`pi-rs` 不支持 `--append-system-prompt` 与 `--no-context-files`；
   - 会话格式：`pi-rs` 使用原生 **v4 JSONL**（`kind: "header"` / `version: 4` / `createdAt` / `kind: "entry"` / `kind: "fact"`），并在 `switch_session` / `--session` 明确拒绝旧版 v3 文件。
3. **输入框能力受限于纯文本 `NSTextView`**：现有 `ComposerTextView` 缺少 TextKit 2 排版能力、实时 `@file` / `/command` 渲染高亮、光标锚定的无焦点补全浮窗、中文 IME 组合态防误发保护，以及面向编码工作流的图片/长文本智能粘贴体验。

阶段 1 的目的是把「`pi-rs` 运行时基座 + 重度 Composer」两根主干做实做干净，为阶段 2 与阶段 3 提供低耦合底座。

---

## 2. 目标、非目标与反目标

### 目标（Goals）
1. **收口为单一内置 Harness（`pi-rs` 专属），保留可扩展接口**：
   - 保留 `AgentRuntime` 协议、`HarnessDescriptor`、`HarnessCapabilities`、`HarnessRegistry`、可扩展 `HarnessID` 值类型与工厂注册机制，以及协议化会话扫描扩展点，使未来接入其他 Harness 无需改造会话控制器与核心架构。
   - 移除 6 个非 Pi 具体 Harness 实现及其专属服务（`Oh My Pi`、`DeepSeek Harness`、`Claude Code`、`Codex`、`OpenCode`、`Muse Code`）。
   - 收口单运行时桌面 UI：合并设置页 `Harnesses` + `Diagnostics` 为统一 **`Pi`** 设置 Tab；移除侧边栏顶部 `Pi ⌄` 切换器与模型选择器中的 `Harness > Pi` 层级；「打开/添加项目文件夹」直接按默认配置进入新会话，不再每次强制弹出 `NewProjectSheet`（项目级 Provider/Model 覆盖保留在 `ProjectSettingsSheet`）。
2. **`pi-rs` 专属一等适配（锁、路径、CLI 参数、v4 会话与 RPC 回归）**：
   - `ProjectTrustService` 切换为 `flock()` 文件锁（锁定 `<agentDir>/trust.json.lock` 普通文件且不删除），与 `pi-rs/domains/coding/src/host/trust/store.rs` 完全对齐。
   - `PiPaths` 与子进程启动参数统一对齐 `pi-rs`：`PI_AGENT_DIR` 为唯一主环境变量（默认 `~/.pi/agent`），`sessionsDirectory` 尊重 `settings.json` 的 `sessionDir` 与 `<agentDir>/sessions`；不再产生客户端与子进程目录分裂，同步更新 `PiPathsTest.swift`。
   - 停止向 `pi-rs` 传递不存在的 `--append-system-prompt` 与 `--no-context-files`；`HarnessCapabilities` 新增 `.cliSystemPromptAppend` 能力位（`pi-rs` 默认关闭），`ProjectSettingsSheet` 在当前运行时不支持时隐藏系统提示词文本框并引导用户使用 `.pi/APPEND_SYSTEM.md`。
   - `SessionIndex` 与 `PiSessionHistoryReader` 原生支持 **`pi-rs` v4 JSONL**；识别旧版 `.legacyV3` 文件并在用户点击打开时拦截提示（保持当前会话、不启动 `pi-rs`、不修改原文件，提供「新建 v4 会话」入口，阶段 1 不提供导入功能）。
   - 安装/更新渠道切换为 `@pi-rs/cli`（并在本地软链/源码构建二进制时禁用应用内 npm 更新），对独立 Rust 二进制遇 JS 扩展报错给出明确诊断。
   - 在 `Tools/SmokeTest/` 补齐 v4 JSONL 单测及基于本机 loopback Mock HTTP Provider 的零费用 `pi-rs` RPC 全链路回归（覆盖 `prompt`/`steer`/`follow_up`/`abort`/`compact`/`fork`/`switch_session`/`bash` 与扩展 UI）。
3. **接入 `STTextView` 重构重度 Prompt Composer**：
   - 通过 Swift Package Manager 向 `PiCode.xcodeproj` 引入 `krzyzanowskim/STTextView`，依赖严格隔离在 `PiCode/Features/Composer/`。
   - 用自封装的 `NSViewRepresentable`（AppKit `STTextView` + `NSScrollView`）替换现有 `ComposerTextView` 内部的 `NSTextView`。
   - 实现 `ComposerTokenHighlightPlugin: STPlugin`：通过 TextKit 2 渲染属性（`NSTextLayoutManager.addRenderingAttribute`）对 `@path` 与行首 `/command` 实时着色，不污染底层文本、撤销栈与复制粘贴。
   - 实现光标锚定的无焦点补全浮窗（`NSPanel`）：支持多行文本任意光标位置触发 `@` 与行首 `/`，焦点留在 `STTextView`，完整响应 `↑`/`↓`/`Tab`/`Enter`/`Esc`。
   - 实现中文/日文 IME 防误发保护（`hasMarkedText()` 优先放行系统输入法）。
   - 实现智能粘贴拦截：剪贴板图片/文件 URL 转附件芯片；超长纯文本（默认 `> 20` 行或 `> 2000` 字符）折叠为可预览/可展开/可删除的「粘贴文本片段芯片」（`⌥⇧⌘V` 保留纯文本直粘）。
   - 保持既有 2–6 行自适应高度、`SendKey` 双模式、`Shift+Return` 换行、`Option+Return` Follow-up、草稿持久化、听写、以及 `Localizable.xcstrings` 的 `en` + `zh-Hans` 双语同步；升级 `Tools/SmokeTest/run-composer.sh` 与 `ComposerKeyTest.swift` 覆盖上述能力。

### 非目标（Non-goals）
- 不在阶段 1 替换中栏 `MarkdownView`（留给阶段 2 `Textual`）。
- 不在阶段 1 改造右栏 `InspectorView` 为多 Tab 工作区或引入 `CodeEditSourceEditor` / `SwiftTerm`（留给阶段 2）。
- 不在阶段 1 引入 `KeyboardShortcuts`、`MenuBarExtraAccess`、`Luminare` 或 `Sparkle`（留给阶段 3；`AppUpdater.swift` 保持原样）。
- 不兼容旧版 Node/TS Pi（`@earendil-works/pi-coding-agent`）的目录锁与旧环境变量行为。
- 不跨仓库修改 `pi-rs` 源码（例如不在 `pi-rs` 新增 `--append-system-prompt`）。
- 不做旧版 v3 会话的本地只读回放、自动迁移或一键导入为 v4 副本（仅拦截提示与「新建 v4 会话」引导）。
- 不破坏当前分支上已有的未提交 Preview 辅助代码（`PreviewSupport.swift` 等，若引用被移除的非 Pi Harness ID 须同步收敛为 `.pi`）。

### 反目标（Anti-goals）
以下情况即使编译通过也视为阶段 1 失败：
- 删除非 Pi 适配器时破坏 `AgentRuntime` / `HarnessDescriptor` / `HarnessRegistry` 可扩展接口，导致未来无法无痛注册新 Harness。
- 保留 `mkdir` 目录锁导致 `Pie` 与 `pi-rs` 操作 `trust.json.lock` 时发生 15 秒卡死或 `EISDIR` 报错。
- 向 `pi-rs` 传递 `--append-system-prompt` 或 `--no-context-files` 导致独立 Rust `pi` 启动失败。
- `STTextView` 的 SPM 依赖泄露进 `PiCode/Models/`、`PiCode/Services/` 或 `PiCode/Shared/`，破坏 `Tools/SmokeTest/` 下其他纯 `swiftc` 冒烟脚本。
- 通过修改 `NSTextContentStorage` 永久属性来做 `@`/`/` 高亮，污染 `⌘Z` 撤销栈或纯文本复制。
- 中文输入法拼音选词按 `Enter` 时误发送未完成提示词。
- 破坏 `PiCode.xcodeproj/project.pbxproj` 中的 `DEVELOPMENT_TEAM = 86R6A58X39` 或 `PBXFileSystemSynchronizedRootGroup` 结构。
- 新增或修改用户可见文案时遗漏 `Localizable.xcstrings` 的 `zh-Hans` 翻译或破坏应用内即时语言切换。

---

## 3. 约束与项目现状

1. **开发环境与基线**：macOS 27.3、Xcode 27.3、Swift 6.0 严格并发、`MACOSX_DEPLOYMENT_TARGET = 27.0`、`PBXFileSystemSynchronizedRootGroup`。
2. **本机 `pi-rs` 实况**：
   - `/Users/bytedance/.local/bin/pi` 软链至 `/Users/bytedance/.local/bin/pi-rs`（`pi 1.0.2`），源码位于 `/Users/bytedance/Documents/pi-rs-community/pi-rs`。
   - 支持的启动参数：`pi --mode rpc`、`--session <path>`、`--approve` / `--no-approve`、`--model <id>`、`--agent-dir <dir>`、`--session-dir <dir>`。
   - **不支持** `--append-system-prompt`、`--no-context-files`。
   - 根目录解析：`PI_AGENT_DIR` → `~/.pi/agent`；信任锁：`<agent_dir>/trust.json.lock` 普通文件 + `flock()`；会话格式：原生 v4 JSONL。
3. **现存分支状态**：分支 `feat/platform-upgrade-and-localization` 存在未提交的 Xcode Preview 辅助改动（`PreviewSupport.swift` 及 7 处 `#if DEBUG` 钩子），阶段 1 改动须与之一致并保持 Preview 可编译。
4. **冒烟测试体系**：`Tools/SmokeTest/` 下服务/模型层脚本使用独立 `swiftc` 编译，须维持零第三方依赖；Composer 冒烟测试随 `STTextView` 引入改为工程/SPM 构建验证。

---

## 4. 方案对比与选型（Approaches）

在讨论阶段评估了 3 条演进路线：

| 方案 | 范围 | 优点 | 权衡 |
| :--- | :--- | :--- | :--- |
| **方案 A** | 仅 `pi-rs` 适配 + `STTextView` + `KeyboardShortcuts`/`MenuBarExtraAccess` | 改动面最小、最快出可用版 | 保留手写 Markdown 与单视图只读 Inspector，未发挥工作台上限 |
| **方案 B** | 方案 A + 引入 `Luminare` 与 `Sparkle` 全套外壳库 | 设置页与更新体系一步到位 | 引入 `SwiftUIIntrospect` 等传递依赖，在 macOS 27 下维护风险较高 |
| **方案 C（已选定，分三阶段）** | **单 Pi 运行时收口（留可扩展接口）+ `pi-rs` 适配 + `STTextView` + 阶段 2 渲染/编辑器/终端换血 + 阶段 3 桌面原生质感** | 最终成为原生 IDE 级 `pi-rs` 工作台，且通过 3 阶段隔离风险、每阶段独立可验收 | 总工程量大，必须严格按阶段划分依赖边界与验收标准 |

用户明确拍板的核心边界（已纳入设计）：
1. **移除多 Harness 具体实现，仅保留 `pi`（`pi-rs` 专属），同时保留可扩展接口**；
2. **不跨仓库改 `pi-rs`**，`Pie` 停止传递 `--append-system-prompt` 并引导 `.pi/APPEND_SYSTEM.md`；
3. **点击旧版 `.legacyV3` 会话时拦截提示**（留在当前页面、不启动 `pi-rs`、不提供导入按钮，提供「新建 v4 会话」引导）；
4. **收口单运行时 UI**：合并设置页 `Harnesses` + `Diagnostics` 为统一 **`Pi`** Tab，隐藏侧边栏和模型选择器中的 Harness 切换器，打开项目文件夹时跳过 `NewProjectSheet` 直接按默认配置进入。

---

## 5. 阶段 1 详细设计

### 5.1 单内置运行时收口与可扩展接口保留

#### 保留的可扩展接口（`PiCode/Harness/`）
- **`HarnessID`**：由封闭 7-case 枚举调整为可扩展值类型 `struct HarnessID: RawRepresentable, Codable, Hashable, Identifiable, Sendable`，内置 `static let pi = HarnessID(rawValue: "pi")`，并保留 `Codable` 单值字符串编码以完全兼容既有 `UserDefaults` / SQLite 数据。
- **`AgentRuntime` 协议**：保持命令与事件契约不变。
- **`HarnessCapabilities`**：新增 `.cliSystemPromptAppend` 能力位；`.piFamily` / `.piRS` 默认**不包含** `.cliSystemPromptAppend`，便于未来兼容支持命令行附加系统提示词的运行时。
- **`HarnessDescriptor`、`HarnessRegistry`、`AgentRuntimeFactory`**：
  - `HarnessDescriptor.all` 默认仅包含 `.pi`（描述为 `Pi (pi-rs)`）；
  - `AgentRuntimeFactory` 改为可注册工厂表（默认注册 `.pi` → `PiRPCClient`），不再对已移除的 6 个 Harness 做静态 `switch`。
- **`HarnessSessionProvider`（协议扩展点）**：替代硬编码的多 Harness 扫描逻辑，默认仅注册 Pi 会话扫描器（`SessionIndex`）。

#### 移除的具体非 Pi 实现
- 删除 `PiCode/Harness/Adapters/` 下 `ClaudeCodeRuntime.swift`、`CodexRuntime.swift`、`DeepSeekRuntime.swift`、`MuseRuntime.swift`、`OpenCodeRuntime.swift`（及不再被任何文件引用的 `AgentRuntimeSupport.swift` 辅助代码）。
- 删除 `OMPProviderService.swift`、`DSHProviderService.swift`、`CodexProviderService.swift`、`DeepSeekSessionHistory.swift`。
- 精简 `HarnessProviderCatalog.swift`、`LocalHarnessAccountService.swift`、`HarnessLaunch.swift`、`PiRPCClient.swift`（移除 `ohMyPi` 专属的 `negotiate_protocol` v2 逻辑）。
- 历史偏好兜底：`PreferencesStore` / `SessionCatalogDatabase` 读到已移除的旧 `harnessID` 时平滑回退到 `.pi`（且不崩溃）。

#### 单运行时 UI 收口（对应决策 4B）
- **设置页合并**：将原 6 个 `SettingsTab` 收敛为 5 个——把原 `Harnesses`（安装/版本/更新 + `auth.json` API 密钥）与 `Diagnostics`（`PiSettingsTab`：二进制路径与软链目标、额外启动参数、配置文件快捷打开、诊断载荷日志）合并为统一的 **`Pi`** Tab（同步更新 `SettingsTab`、`SettingsView`、`PaletteCommand` 深链、Xcode Previews 与 `Localizable.xcstrings`）。若未来注册了多个 Harness，该 Tab 可通过 `descriptors.count > 1` 扩展出多运行时分段。
- **侧边栏与模型选择器**：当 `harnesses.descriptors.count <= 1` 时，`SidebarHeader` 隐藏顶部 `Pi ⌄` 切换菜单（改为静态标题或直接不占下拉交互）；`ComposerModelPicker` 去掉 `Harness > Pi` 钻取行，直接呈现 Provider 与 Model 搜索列表。
- **跳过 `NewProjectSheet`**：点击「打开/添加项目文件夹」时，若当前仅注册单个可用运行时，直接将目录加入项目列表并按默认配置开启新会话，不再弹出 `NewProjectSheet`（收敛 `RootView` 中 `pendingNewProjectPath` 的弹窗流程；项目级 Provider/Model 覆盖继续在侧边栏项目右键 `ProjectSettingsSheet` 中修改）。
- **`ProjectSettingsSheet` 调整**：检查 `harness.capabilities.contains(.cliSystemPromptAppend)`——对 `pi-rs` 隐藏自由编辑的 System Prompt 文本框，改为展示轻量说明（提示在项目根目录放置 `.pi/APPEND_SYSTEM.md` 即可由 `pi-rs` 自动加载，并附带检查/在 Finder 中定位的辅助提示；若历史 `ProjectSettings` 里存有旧的 `systemPrompt` 字符串，忽略不传递但不崩溃）。

---

### 5.2 `pi-rs` 专属一等适配

#### 1. 路径、锁与进程启动对齐（对应决策 1A & 2A）
- **`PiPaths`**（`PiCode/Services/SessionIndex.swift`）：
  - `agentDirectory`：仅读取 `PI_AGENT_DIR`（支持 `~` 与 `file://` 展开），未设置时回退到 `~/.pi/agent`。
  - `sessionsDirectory`：优先读取 `<agentDirectory>/settings.json` 中的绝对路径 `sessionDir`，否则为 `<agentDirectory>/sessions`。
  - 启动 `pi-rs` 子进程时与 `PiPaths` 保持同一环境，不再因旧版 `PI_CODING_AGENT_*` 变量产生 split-brain；同步更新 `Tools/SmokeTest/PiPathsTest.swift`。
- **`ProjectTrustService` 切换为 `flock()` 文件锁**：
  - 对 `<agentDir>/trust.json.lock` 使用 `open(..., O_CREAT | O_RDWR, 0o600)` + `flock(fd, LOCK_EX)` 获取排他锁，写入 `trust.json` 后 `flock(fd, LOCK_UN)` + `close(fd)`，**绝不删除 `trust.json.lock`、绝不 `mkdir` 同名目录**。
  - 若历史遗留了一个同名目录（旧版 `Pie` 残留的 `trust.json.lock/`），加锁前检测到是空目录则安全清理后再创建常规锁文件，避免升级后首次写入失败。
- **CLI 参数清理**：
  - `HarnessLaunch.piFamilyArguments`：仅当 `descriptor.capabilities.contains(.cliSystemPromptAppend)` 时才追加 `--append-system-prompt`（`pi-rs` 下不传）。
  - `SessionTitleService.swift`：移除 `pi-rs` 不存在的 `--no-context-files` 参数（*我们的工程决策*）。

#### 2. 安装/更新渠道与独立 Rust 二进制诊断（*我们的工程决策*）
- **`HarnessDescriptor(.pi)`、`SetupViews`、`HarnessUpdateChecker`**：
  - 统一指向 **`@pi-rs/cli`**（安装命令 `npm install --global @pi-rs/cli`、`bun install -g @pi-rs/cli`），检测版本更新检查 `@pi-rs/cli` 而非旧版 `@earendil-works/pi-coding-agent`。
  - 发现路径扫描：`loginShellWhich("pi")` + fallback 列表包含 `~/.local/bin/pi`、`~/.local/bin/pi-rs`、`~/.cargo/bin/pi`、`/opt/homebrew/bin/pi`、`/usr/local/bin/pi`、`~/.bun/bin/pi`、`~/.npm-global/bin/pi`。
  - 在 `PiInstallation` 中记录解析软链后的真实路径（`resolvedExecutableURL`）和安装来源分类（`npm`/`bun`/`localBinary`）：当命中本地软链或 `~/.cargo/bin/pi` 等源码构建产物时，设置页展示实际软链目标并**禁用应用内 npm Update 按钮**（标注「本地安装」），防止误装覆盖。
  - **独立 Rust 二进制与 JS 扩展冲突诊断**：不静默追加 `--no-extensions`；若 `pi-rs` 启动失败且 stderr 包含 JS host / extension 限制提示，在连接横幅中给出明确中英诊断（提示当前 `pi` 为独立原生二进制、无法托管 JS/TS 扩展，建议改用 Node 托管的 `@pi-rs/cli` 或在设置页「额外启动参数」中显式添加 `--no-extensions`）。

#### 3. `pi-rs` v4 JSONL 会话索引与 v3 拦截策略（对应决策 3A）
- **`SessionFormatVersion`**：`.v4` | `.legacyV3` | `.unknown`，写入 `SessionRef`（并升级 `SessionCatalogDatabase` schema 版本触发安全缓存重建）。
- **v4 JSONL 解析（零外部依赖，位于 `PiCode/Services/`）**：
  - Header（首行 `kind == "header"` 且 `version == 4`）：解析 `id`、`cwd`、`createdAt`（毫秒时间戳转 `Date`）、`parentSessionId`。
  - Entry（`kind == "entry"`）：解析消息记录，累计 `messageCount` 并提取首条 `role == "user"` 的文本作为 `firstUserMessage`；`PiSessionHistoryReader` 对 v4 文件做对应消息投影，供打开会话时瞬时首屏预览（`pi-rs` RPC 就绪后由 `get_messages` / `get_entries` 权威覆盖）。
  - Fact（`kind == "fact"`）：解析 `SessionFact::Name`（`name` 字段），以文件中最后一次生效的名称更新 `SessionRef.name`。
- **`.legacyV3` 拦截提示（决策 3A）**：
  - 扫描侧边栏时仍可识别 `type == "session"` 的旧版文件并标记 `.legacyV3`（侧边栏行可带轻量 `v3` 徽章提示）。
  - 用户点击打开 `.legacyV3` 会话（或在 `PiSessionController.switchSession(to:)` 命中 v3 文件）时：**在预检阶段直接拦截，不关闭当前会话、不启动 `pi-rs`、不修改原文件**，弹出/展示清晰的中英提示（说明该文件为旧版 v3 格式，当前 `pi-rs` 仅支持 v4 会话），并提供「新建 v4 会话」快捷按钮。阶段 1 不提供自动迁移或一键导入按钮。

#### 4. `pi-rs` RPC 全链路冒烟验证（*我们的工程决策*）
- 在 `Tools/SmokeTest/` 新增轻量本机 loopback OpenAI-compatible Mock HTTP Server（配临时隔离 `PI_AGENT_DIR` 与测试 `models.json`，不消耗用户额度与真实凭证），通过真实本机 `pi-rs --mode rpc` 端到端回归：
  - 启动、`get_state`、`get_available_models`、`get_commands`、`bash`、`set_session_name`；
  - `prompt`、`steer`、`follow_up`、`abort`、`compact`、`fork`、`switch_session`（含 v4 正常切换与 v3 清晰拒绝）；
  - 扩展 UI 对话框与 v4 JSONL 索引/历史读取单测。

---

### 5.3 基于 `STTextView` 的重度 Composer 设计

#### 1. SPM 依赖与模块边界
- 在 `PiCode.xcodeproj` 添加 Swift Package 依赖：`https://github.com/krzyzanowskim/STTextView`（锁定兼容 Xcode 27.3 / Swift 6.0 的最新稳定版本）。
- **严格隔离**：仅 `PiCode/Features/Composer/` 导入 `STTextView`；`PiCode/Models/`、`PiCode/Services/`、`PiCode/Shared/` 维持零第三方依赖，确保 `Tools/SmokeTest/` 下其他独立 `swiftc` 测试脚本不受影响。

```text
ComposerView (SwiftUI)
  ├── Tray / ContextStrip (既有)
  ├── AttachmentRow (图片芯片 + 文本文件芯片 + 长文本折叠片段芯片)
  ├── ComposerTextView (NSViewRepresentable -> NSScrollView -> STTextView)
  │     ├── ComposerTokenHighlightPlugin (STPlugin, TextKit 2 rendering attributes)
  │     ├── IME / 键位仲裁 (hasMarkedText -> 补全浮窗 -> Option/Shift -> SendKey)
  │     ├── 智能粘贴/拖放拦截 (图片 / 文件 URL / 长文本折叠 + ⌥⇧⌘V 纯文本逃生门)
  │     └── Caret Geometry Provider (TextKit 2 光标屏幕矩形)
  ├── ComposerCompletionPanelController (nonactivatingPanel NSPanel + SwiftUI 补全列表)
  └── ControlRow (附件按钮 / Trust / Model & Reasoning / 听写 / 发送与停止)
```

#### 2. 核心交互与实现契约
- **自适应高度（Auto-Grow）**：保持 `ComposerMetrics` 的 2–6 行约束（`minimumLines = 2`、`maximumLines = 6`），通过 TextKit 2 `textLayoutManager` 实时测量排版高度并在 `[editorMinHeight, editorMaxHeight]` 内驱动 SwiftUI 布局，超过 6 行后在 `NSScrollView` 内滚动。
- **实时语义高亮插件（`ComposerTokenHighlightPlugin: STPlugin`）**：
  - 高亮行首 `/command` token 与空白后出现的 `@relative/path` token。
  - 使用 TextKit 2 `NSTextLayoutManager.addRenderingAttribute(...)` 施加临时渲染样式（前景色 + 轻量底色），**绝不写入 `NSTextContentStorage` 永久属性**，保证 `⌘Z` 撤销历史与纯文本复制 100% 干净。
- **光标锚定补全浮窗（`ComposerCompletionPanelController`）**：
  - 触发词检测升级为**基于当前光标偏移向前扫描**（不再局限于文本末尾），支持多行正文中间任意位置输入 `@` 触发文件搜索，以及行首 `/` 触发命令/Skill 补全。
  - 基于 TextKit 2 光标矩形转换为屏幕坐标，弹出无边框圆角 `.nonactivatingPanel` 样式 `NSPanel`（内嵌 SwiftUI 列表）。优先弹在光标上方，空间不足时自动翻转至下方，并水平夹紧在所属窗口范围内；窗口失焦、移动或缩放时同步关闭/重算位置。
  - 补全展示期间焦点始终停留在 `STTextView`：`↑`/`↓` 切换候选项、`Tab` 或 `Enter` 替换触发区间并将光标置入插入内容之后、`Esc` 仅关闭浮窗不清空已输入文本。
- **键盘与中文 IME 仲裁（严格优先级）**：
  1. `textView.hasMarkedText()` 为 `true` → 无条件放行给系统输入法；
  2. 补全浮窗打开 → `↑`/`↓`/`Tab`/`Enter`/`Esc` 交由补全控制器；
  3. `Option + Return` → 触发 Follow-up 队列发送（`onFollowUp`）；
  4. `Shift + Return` → 插入换行；
  5. 根据 `PreferencesStore.SendKey`（`.returnKey` / `.commandReturn`）决定发送或换行；
  6. 浮窗关闭时按 `Esc` → 触发既有 `handleEscape` 中断运行中任务。
- **智能粘贴拦截**：
  - 重写 `paste:`：剪贴板含图片数据（截图 PNG/TIFF）或文件 URL 时直接转为 `Attachment` 加入顶部 `AttachmentRow`；
  - 纯文本超过折叠阈值（默认 `> 20` 行或 `> 2000` 字符）时自动转为「粘贴片段芯片」（显示行数与字符数，支持点击 Popover 预览全文、点击「展开回输入框」插回当前光标处、或一键删除），发送时随 Prompt 透传给 `pi-rs`（与现有文本附件语义一致）；
  - `⌥⇧⌘V`（粘贴并匹配样式）保留为纯文本直接粘贴，绕过折叠阈值。
- **占位符、听写、草稿与本地化**：
  - 占位符基线与正文严格对齐，跟随 `AppTheme.composerFill` 明暗切换；保留 macOS 听写、草稿按 `draftKey` 持久化、拖拽文件高亮框；所有新增文案（`v3` 提示、合并后的 `Pi` 设置页、长文本粘贴芯片与诊断信息）均同步补全 `Localizable.xcstrings` 的 `en` 与 `zh-Hans`。

#### 3. 冒烟测试升级（`Tools/SmokeTest/run-composer.sh`）
- 调整 `run-composer.sh` 与 `ComposerKeyTest.swift` 以适配引入 SPM `STTextView` 后的构建方式（例如通过 `xcodebuild` / 正式单元测试 target 执行），覆盖：
  - 全键位矩阵（`Return`、`Shift+Return`、`Option+Return`、`⌘+Return`、`Esc`、双 `SendKey` 模式、补全打开态、IME `hasMarkedText()` 模拟态）；
  - `ComposerTokenHighlightPlugin` 对 `@path` / `/cmd` 的匹配与“底层纯文本不变”断言；
  - 光标中间位置触发 `@` 补全与区间精确替换；
  - 长文本粘贴折叠阈值、芯片展开与 `⌥⇧⌘V` 直粘行为。

---

## 6. 留给实现阶段自主决断的事项（What's Left to the Builder）

以下工程细节由实现阶段按实际编译与运行时表现拍板，无需再次确认：
- `STTextView` 具体锁定的最新 Swift 6 兼容版本号，以及是否启用 `STTextView-Plugin-TextFormation`（若对中文/Markdown 写作有干扰则不启用）。
- `ComposerTokenHighlightPlugin` 的具体明暗色值与圆角/底色细节（遵循 `AppTheme` 语义色规范）。
- 粘贴片段芯片的预览方式（Popover 或 Sheet）及展开按钮微交互。
- `SessionCatalogDatabase` 版本递增后的缓存重建方式。
- `Tools/SmokeTest/run-composer.sh` 内部采用 `xcodebuild test`（新增 `PiCodeTests` target）还是复用 Xcode 构建产物链接运行的具体接线，只要保证一键脚本可运行且断言完整。

---

## 7. 验收标准（Definition of Done）

1. `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build` 在 Swift 6.0 / macOS 27.0 下零 error 编译通过，且保留 `DEVELOPMENT_TEAM = 86R6A58X39` 与 `PreviewSupport.swift` 等未提交预览能力。
2. 工程仅内置 `pi`（`pi-rs`）运行时，`AgentRuntime` / `HarnessDescriptor` / `HarnessRegistry` / `HarnessSessionProvider` 可扩展接口完好；旧偏好非 Pi ID 自动回退至 `.pi`；设置页已合并为统一 `Pi` Tab，侧边栏与模型选择器已收口，打开项目文件夹直接进入会话不再强制弹 `NewProjectSheet`。
3. `ProjectTrustService` 使用 `flock()` 文件锁且与 `pi-rs` 并发读写无死锁/无 `EISDIR`；`PiPaths` 对齐 `PI_AGENT_DIR`；不再传递 `--append-system-prompt` 与 `--no-context-files`。
4. 针对本机 `pi-rs`：v4 JSONL 索引（标题/首条消息/时间戳/父会话）与会话恢复正常；点击 `.legacyV3` 会话稳定拦截并提示「新建 v4 会话」；基于 loopback Mock Provider 的 RPC 全链路冒烟测试通过。
5. `STTextView` Composer 在真实窗口与自动化测试中均通过：2–6 行自适应高度、实时 `@file`/`/cmd` 渲染高亮、任意光标位置锚定浮窗补全、中文 IME 防误发、截图/文件与长文本折叠粘贴；所有新增与修改文案在 `en` 与 `zh-Hans` 下完整覆盖且支持即时切换。
