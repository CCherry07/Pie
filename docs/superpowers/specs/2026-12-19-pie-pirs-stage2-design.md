# Pie（PiCode）面向 `pi-rs` 的 macOS 工作台重构 — 阶段 2 设计文档

- **日期**：2026-12-19
- **状态**：Approved（已确认，进入阶段 2 实施计划拆解）
- **前置基线**：阶段 1 已完成（分支 `feat/pirs-workbench-stage1`，commit `2fcb790`：单一内置 `pi-rs` 运行时、可扩展 `HarnessID`/`HarnessRegistry` 接口、v4 JSONL + v3 拦截、`flock()` 信任锁、`STTextView` Composer）。
- **总体路线**：阶段 2（本文档范围）→ 阶段 3（全局快捷键、`MenuBarExtraAccess` 菜单栏常驻、参考 `Luminare` 与 macOS 27 原生材质抛光设置页与浮窗）。

---

## 1. 意图与背景

阶段 1 打稳了 `pi-rs` 运行时基座和重度 Composer，但对照 T3 Code、Orca、Conductor、Craft Agents、Reviu 与 Zed Agent Panel，工作台核心使用闭环仍有五个显著短板：

1. **Markdown 渲染维护面重且质感一般**：自研 `MarkdownView` 虽支持流式安全渲染和 `picode://` 跳转，但代码块、表格、选择复制与长文排版持续需要手写维护。
2. **右栏是单视图只读查看器，且仓库已有未接线资产**：`InspectorView` 只能看最后点击的单个产物，既不能同时挂多份代码/Diff，也没把已写好的 `ChangesPane`、`ContextPane`、`SessionTreeBuilder` 接出来；同时无法在客户端内直接改几行代码保存，也不能在 Diff 行上留批注一键喂回 `pi-rs`。
3. **底部终端不是真实 PTY**：`TerminalPanel` 目前只调 `pi-rs` 的 `bash` RPC，跑不了交互式命令（Vim/TUI/SSH/带密码提示/常驻 dev server）。
4. **后台运行缺少真实提醒**：`SettingsView` 里虽然有 `notificationsEnabled` 开关，但全仓库未接入 `UNUserNotificationCenter`；多会话并行时无法一眼看出哪个后台会话已经完成、报错或停在扩展确认弹窗上。
5. **视觉细节噪点偏多**：`#303030` inline code 胶囊在密集列表里抢正文视线，Composer 左下角橙色 `Full access` 常亮制造视觉疲劳，深色灰阶（`#181818` / `#212121` / `#343434`）跨度略硬，侧栏缺少极简状态/变更微信息。

阶段 2 的目标是：**一次性补齐三个原生重组件（`Textual`、`CodeEditSourceEditor`、`SwiftTerm`），重组统一多 Tab 右栏与底部双模式终端，打通 P0 审查/通知/视觉闭环，让 `Pie` 跨入真正日常可用的原生 IDE 级 `pi-rs` 工作台。**

---

## 2. 目标、非目标与反目标

### 目标（Goals）
1. **中栏 Markdown 升级为 `gonzalezreal/textual`**：
   - 保持 `MarkdownView(text:isStreaming:)` 既有对外签名（当前仅 `TranscriptRowView.swift:246` 与 `ToolGroupView.swift:326` 两个调用点）。
   - 保留 `picode://file?path=...&line=...` 跳转、自定义折叠代码块（含语言标签、一键复制、长代码块默认折叠或手动展开）以及流式输出稳定渲染与原生文本选择。
2. **右栏升级为统一多 Tab 工作区**：
   - 固定工具 Tab：**`Changes`**（接通并精简 `ChangesPane`）、**`Context`**（接通 `ContextPane`）、**`Tree`**（基于现有 `SessionTreeBuilder` + 接通 `pi-rs` `navigate_tree` RPC，支持原地切分支、可选分支摘要生成与仅限 user 消息的 `Fork`）。
   - 通知视图：**`Notifications`** 保持由右上角铃铛切换（打开时替代 Tab 栏并保留与检视器开关的互斥高亮，不作为第 4 个固定 Tab 挤压 Tab 栏宽度 — *我们的工程决策*）。
   - 动态可关闭 Tab：点击转录中的文件链接 / 修改卡片 / 工具调用时打开对应 Tab（可编辑文件、Diff 审查、工具输出），避免每次点击覆盖上一个视图；支持关闭、`⌘W`（焦点在右栏时）、中键关闭或右键「关闭其他」。
3. **可编辑代码 Tab（`CodeEditSourceEditor`）**：
   - 接入 `CodeEditApp/CodeEditSourceEditor`，提供 Tree-sitter 语法高亮、行号、查找替换与直接编辑能力。
   - 缓冲区按**规范文件路径全应用共享**（`SharedDocumentStore`，挂在 `AppState` 下，跨会话打开同一文件共享同一份脏状态 — 用户已确认）；`⌘S` 写回磁盘并自动刷新 Git 变更；当 `pi-rs` 在磁盘修改同一文件时，干净缓冲区自动热重载，脏缓冲区顶部弹出轻冲突条（「重新加载磁盘版本」/「保留当前编辑」）。关闭脏 Tab / 删除相关会话 / `⌘Q` 退出应用时均弹「保存 / 丢弃 / 取消」。
4. **自研 Diff 审查 + 行级批注一键回传 Composer**：
   - 复用并增强 `InspectorArtifactRendering.parseDiff`（`GitDiffLine`），支持 Unified / Split 双模式切换。
   - `ChangesPane` 移除原本底部内嵌的 `diffView`，仅承担文件清单职责（主点击打开或聚焦 `diff(path)` Tab），消除双份 Diff 视图冗余（*我们的工程决策*）。
   - 在 Diff 任意代码行（新增/删除/上下文）悬停出现 `+` 批注按钮，支持编写/编辑/删除行级评论；批注暂存在会话级内存草稿池中，按 `(filePath, source, side, lineNumber)` 锚定（避免切换 `Working Tree` / `Staged` 误判失效 — *我们的工程决策*）。底部或顶栏展示「发送 N 条批注到输入框」操作，点击后以清晰结构化 Markdown（含文件路径、行号、代码片段引用与评论）插入 Composer 供用户审阅或直接发送。
5. **底部 `TerminalPanel` 升级为 `SwiftTerm` 真实 PTY（保留 `Pi bash` 轻切换）**：
   - 保持底部横向拖拽面板形态（`⌃\`` 开关），默认显示真实本地 PTY（`SwiftTerm.LocalProcessTerminalView`，启动用户 login shell，工作目录为当前项目根目录）。
   - 面板顶栏提供轻量模式切换：`Shell`（真实 PTY）↔ `Pi bash`（复用现有 `TerminalPane`，命令经 `pi-rs` `bash` RPC 写入当前会话记录）。
   - PTY 由独立的 `TerminalSessionManager`（挂在 `AppState` 下，按 `controllerKey` 索引 — *我们的工程决策*）持有，脱离 `AppState.pruneControllers(limit: 4)` 与 `PiSessionController.restart()`（trust/provider 变更不杀正在跑的 dev server）；仅在显式关闭/重启 Shell、删除会话或退出应用时 `stopProcess()`。
6. **接通 `UNUserNotificationCenter` 系统通知与侧栏极简状态点**：
   - 将既有 `PreferencesStore.notificationsEnabled` 真正接入 `UNUserNotificationCenter`。
   - 触发场景：长任务回合完成（仅当应用非活跃或该会话不是当前正在查看的会话时）、回合失败/中断报错、以及出现等待用户响应的扩展对话框（`select` / `confirm` / `input` / `editor`）。
   - 点击系统通知直接激活窗口并切换到对应会话；侧栏 `SessionRow` 用极简状态点/徽章呈现后台未读完成、错误与等待输入状态（不喧哗、不改变行高）。
7. **美术与交互降噪（Linear / T3 Code / Zed / Codex / cmux 风格基线）**：
   - **skeleton 保持 Codex 三栏比例**，强化微对比与 1px 细边，拒绝霓虹渐变、重阴影和大面积卡片边框。
   - **Inline code 胶囊降噪**：降低 `AppTheme.inlineCodeFill` 的对比与视觉重量（配合紧凑内边距与柔和字色）。
   - **提示色收敛**：Composer 中 `Full access` 默认态改为中性灰低调呈现；仅在需要用户操作或发生异常时（等待审批/重试/报错/上下文 ≥ 80%）点亮语义色。
   - **深色灰阶阶梯微调**：收窄 `#181818` / `#212121` / `#343434` 的硬跳变，Composer 增加极淡顶边/内高光描边；并在 Composer 上下文条增加极克制的 live context 百分比/小进度环（点击直跳右栏 `Context` Tab）。
   - 侧栏 `SessionRow` 支持极轻的第二维度提示（如未读/等待点、悬停或活跃时显示相对时间或 `+/-` 变更微统计）。
   - 所有新增/修改用户可见文案同步更新 `Localizable.xcstrings` 的 `en` 与 `zh-Hans`。

### 非目标（Non-goals）
- 不在本阶段实现 Git Worktree 创建/隔离并行、隐藏 Git ref Checkpoint 一键回滚，以及 Git Stage / Commit / Push / PR 写操作闭环（留给后续独立阶段）。
- 不在本阶段引入 `Luminare`、`KeyboardShortcuts`、`MenuBarExtraAccess` 或 `Sparkle`（阶段 3 范围）。
- 不在本阶段做 Daemon 抽离、SSH 远程执行、移动端 Companion、内置浏览器 Design Mode、看板视图或 Slack/Linear Bot 自动化。
- 不跨仓库修改 `pi-rs` 源码。
- 不魔改 `CodeEditSourceEditor` 去塞 PR 行级批注，Diff 审查继续基于自研 `GitDiffLine` 视图。
- 不在 `PiCode/Models/`、`PiCode/Services/`、`PiCode/Shared/` 中引入任何第三方 SPM 依赖。

### 反目标（Anti-goals）
以下情况即使编译通过也视为阶段 2 失败：
- `Textual`、`CodeEditSourceEditor`、`SwiftTerm` 任一依赖泄露进 `Models/`、`Services/` 或 `Shared/`，破坏 `Tools/SmokeTest/` 独立 `swiftc` 脚本。
- `Textual` 在 Release 或 Debug 构建下无法正常划词复制，或 `picode://file?path=...&line=...` 点击失效，或流式未闭合代码块闪烁崩溃。
- `SwiftTerm` 退出会话/关闭窗口后残留孤儿 shell 子进程，或在 Swift 6 严格并发下存在数据竞争崩溃。
- `CodeEditSourceEditor` 在外部 `pi-rs` 写文件时静默覆盖用户尚未保存的本地编辑，或无提示丢失脏数据。
- Diff 行级批注在用户未确认前就自动调用 `prompt` 发出消息（必须先进入 Composer 或由用户显式点击发送）。
- 正在前台盯着当前会话看时仍弹出烦人的 macOS 系统通知。
- 新增文案遗漏 `zh-Hans` 本地化或破坏应用内即时中英切换。

---

## 3. 约束与项目现状

1. **构建基线**：macOS 27.3、Xcode 27.3、Swift 6.0 严格并发、`MACOSX_DEPLOYMENT_TARGET = 27.0`、`PBXFileSystemSynchronizedRootGroup`、`DEVELOPMENT_TEAM = 86R6A58X39`。
2. **权限与沙盒**：`PiCode/PiCode.entitlements` 当前为空 dict（无 App Sandbox），`SwiftTerm` 直接运行 `/bin/zsh` / login shell 无沙盒阻碍。注意：`UNUserNotificationCenter` 仅在真实签名的 `.app` bundle 中可用（单元测试或非 bundle 调试运行需做安全守卫避免崩溃）。
3. **现有依赖与隔离模式**：`PiCode.xcodeproj` 当前仅依赖 `STTextView`（严格隔离于 `PiCode/Features/Composer/`）。阶段 2 新增 3 个 SPM 包沿用同样隔离原则：
   - `https://github.com/gonzalezreal/textual` → 仅 `PiCode/Features/Conversation/`
   - `https://github.com/CodeEditApp/CodeEditSourceEditor` → 仅 `PiCode/Features/Inspector/`
   - `https://github.com/migueldeicaza/SwiftTerm` → 仅 `PiCode/Features/Session/`（或 `Terminal/` 子目录）
4. **既有可复用资产**：
   - `MarkdownView.swift` 已有 `PiCodeLinkHandler`、`PiCodeOpenFileAction`、`PiCodeOpenChangeAction`、`PiCodeOpenToolAction` 稳定身份机制（`PiCodeActionIdentity`）。
   - `InspectorView.swift:365` 已有 `ChangesPane`；`InspectorPanes.swift:654` 已有 `ContextPane`；`InspectorPanes.swift:310` 已有 `TerminalPane`（`Direct bash`）。
   - `SessionTreeBuilder.swift` 已完成循环安全构建，`PiSessionController.swift:178-179` 已维护 `tree: [PiTreeNode]`、`leafId: String?`、`isLoadingEntries` 与 `fork(fromEntryId:...)` / `branch(afterUserEntryId:...)`。
   - `InspectorArtifactRenderingUtils.swift:53` 已有 `parseDiff(_:)` 与 `GitDiffLine`。
   - `PreferencesStore.swift:70` 已有 `notificationsEnabled: Bool`（默认 `false`），`SettingsView.swift:238` 已有开关 UI。
5. **代码已知注意点**：
   - `Textual` 在 macOS 上存在 `@inlinable` 文本选择编译条件（需验证目标版本是否需要 `TEXTUAL_ENABLE_TEXT_SELECTION`）。
   - `CodeEditSourceEditor` 依赖 `CodeEditLanguages` / Tree-sitter，首次 SPM 解析与编译耗时较长，需锁定兼容 Swift 6.0 的版本并观察构建性能。

---

## 4. 方案对比与选型（Approaches）

| 方案 | 范围与策略 | 优点 | 权衡 |
| :--- | :--- | :--- | :--- |
| **方案 1（已选定）** | **三库全量直上 + 统一多 Tab 架构（一次交付）**：同时引入 `Textual`、`CodeEditSourceEditor`、`SwiftTerm`，同步落地多 Tab 右栏、`Changes`/`Context`/`Tree` 接线、Diff 行级批注、底部双模终端、系统通知与视觉降噪 | 架构一步到位、无过渡态包袱、一次完整升级工作台上限 | 改动面广，需通过严格垂直切片与逐库构建冒烟控制 Swift 6 / macOS 27 兼容性风险 |
| **方案 2** | **同架构分 2A / 2B 两批合入**：2A 零新依赖先做 P0 闭环，2B 逐库替换重组件 | 风险解耦最快出可用中间版 | 需要两轮集成验收与短期并存过渡态 |
| **方案 3** | **极简依赖（仅引 `SwiftTerm`）**：Markdown 继续自研，文件编辑复用阶段 1 的 `STTextView` | 依赖最少、编译最快、包体最轻 | 长期自研 Markdown 维护负担重，编辑体验弱于 Tree-sitter 原生 `CodeEditSourceEditor` |

**决策记录**（用户已确认）：
- 范围：**选项 B**（原定三件套 + 接通未接线资产 + Diff 行级批注 + 系统通知 + 视觉降噪）。
- 终端位置：**底部 `TerminalPanel` 升级为 `SwiftTerm` 真实 PTY + 轻切换保留 `Pi bash`**。
- 实施策略：**方案 1**（一次性完整交付，实施计划中按模块分步验证编译与回归）。
- 美术与交互基准：**Codex 骨架 + Linear / T3 Code 克制感 + CodeEdit / Zed 原生质感 + Orca / Reviu Diff 批注闭环 + cmux 极简状态点**。

---

## 5. 详细设计

### 5.1 整体窗口布局草图

```text
┌───┬─────────────────┬──────────────────────────────────────┬─────────────────────────────┐
│   │ Sidebar         │ [folder] project  [≡] [🔔] [▤]       │ Changes | Context | Tree |+ │  ← 固定 + 动态 Tab 栏
│   │ + New chat      ├──────────────────────────────────────┼─────────────────────────────┤
│ R │                 │                                      │ file.swift ●  [Unified|Split]│  ← Tab 内工具栏
│ a │ Pinned          │  Transcript (Textual StructuredText) │ ─────────────────────────── │
│ i │  ▸ Pie          │  - 流式 Markdown + 折叠代码块          │  CodeEditSourceEditor       │
│ l │  ● fix-rpc  +12 │  - picode:// 可点击文件跳转            │  OR 自研 Diff 审查 + [+ 批注]│
│   │  ○ stage-2  ·   │  - 降噪后的 inline code               │  OR Changes / Context / Tree│
│   │                 │                                      ├─────────────────────────────┤
│   │                 │  ╭─ Composer (STTextView) ─────────╮ │ [💬 3 条 Diff 批注] [填入]   │  ← 批注汇总条（有批注时显示）
│   │                 │  │ +  Full access  ctx 24%   ↑     │ └─────────────────────────────┘
│   │                 │  ╰─────────────────────────────────╯
│   │                 ├──────────────────────────────────────┤
│   │                 │ [Shell (PTY) | Pi bash]  +  ×  ↗     │  ← 底部拖拽式 TerminalPanel
│   │                 │ zsh % cargo test -p pi-rpc           │     (默认 SwiftTerm 真实 PTY)
└───┴─────────────────┴──────────────────────────────────────┴─────────────────────────────┘
```

关键边界：
- 左栏 `AppRail` + 可折叠 `SidebarView` 结构维持不变，仅增强 `SessionRow` 状态点与轻量次级信息。
- 中栏顶部 `ContentHeader` 保持简洁；底部 `TerminalPanel` 与 `ConversationView` 同属中栏纵向分栏，Composer 仍悬浮在转录区域底部（不压住 `TerminalPanel`）。
- **窗口与右栏宽度约束（*我们的工程决策*）**：`RootView` 对 `inspectorWidth` 动态钳制为 `max(300, min(720, windowWidth - chromeWidth - 320))`，确保在 `PiCodeApp` 现有 `minWidth: 900` 下中栏转录区始终保留 ≥ `320pt` 可读宽度（不会被 `.layoutPriority(1)` 挤成 `12pt`）；当用户在窄窗口下显式点击 `Split` 且右栏不足 `560pt` 时，可自动收起左侧栏释放空间，仍不足则回退 Unified 并在按钮 Tooltip 提示。

---

### 5.2 中栏 Markdown 渲染升级（`gonzalezreal/textual`）

**模块边界**：仅 `PiCode/Features/Conversation/` 导入 `Textual`。

1. **保持 `MarkdownView` 对外契约**：
   - 维持 `struct MarkdownView: View, Equatable`（`text: String`, `isStreaming: Bool = false`），`TranscriptRowView.swift:246` 与 `ToolGroupView.swift:326` 无需改调用接口。
   - 内部替换为 `StructuredText(markdown: text)`，保留 `PiCodeLinkHandler`（`\.openURL`）拦截 `picode://file?path=...&line=...`，其余 URL 走 `WorkspaceLauncher.openWebURL`。
   - **保留裸 `path:line` 自动链接**：继续沿用 `MarkdownInline.linkingFileReferences(_:)`（`PiCode/Shared/Text/Markdown.swift:393`）的能力，在送入 `Textual` 前经由**围栏代码块与行内代码感知**的流式安全预处理器将正文中的裸 `Sources/App.swift:42` 转为 `picode://file?path=...&line=...` 链接，避免多数模型回复退化为不可点击纯文本（*我们的工程决策*）。同步照顾 `TranscriptRowView.swift:289`（`MarkdownInlineText`）与 `DebugRenderBench.swift:260`（`MarkdownParser.parse`）两处既有调用。
2. **自定义 `CodeBlockStyle`（折叠代码块 + 复制）**：
   - 实现 `PiCodeBlockStyle: StructuredText.CodeBlockStyle`：顶部细条显示语言标签（缺失时省略）、折叠/展开切换按钮、复制按钮（复用既有 `CopyButton` 反馈）。
   - 长代码块默认折叠规则：行数 > `24` 行且非流式进行中时默认收起至预览高度（显示「展开其余 N 行」）；流式生成中（`isStreaming == true`）保持展开或自然增长，避免代码边吐边抖动折叠。用户手动展开/折叠状态按代码块内容索引在单视图 `@State` 内保持，避免流式 refresh 重置。
   - 代码块字体严格使用 `Typography.codeBlock`（`13pt` 等宽），Inline code 字体与样式对齐视觉降噪令牌（见 §5.7）。
3. **流式稳定性与选择复制**：
   - 启用 `.textual.textSelection(.enabled)`，并在 Xcode 工程/构建验证阶段实测 Release 配置下跨块划词与代码块独立选择行为（必要时按 `Textual` 要求配置 `TEXTUAL_ENABLE_TEXT_SELECTION`）。
   - 对未闭合代码围栏、超长单消息（> 100KB）和表格渲染进行冒烟验证；确保 `Textual` 样式映射覆盖 heading（仅用字重区分、保持 `Typography.baseSize = 14`）、quote、task list、table、divider 与 inline code。
4. **旧解析器清理**：
   - 在 `Textual` 全量验证通过后，移除不再引用的旧 `MarkdownBlockView` / `MarkdownParser` 死代码（若 `picode://` 链接解析或纯文本提取仍有外部复用，将纯字符串工具保留在原位并确保无冗余双重渲染路径）。

---

### 5.3 右栏多 Tab 工作区模型（`InspectorWorkspaceModel`）

**状态归属**：每个会话控制器（`PiSessionController`）持有或以 `controllerKey` 为键在 `AppState` 维护一套 `InspectorWorkspace` 状态（切换会话时各自记住打开的 Tab 与选中项，关闭应用不强制跨重启持久化未保存临时 UI，符合现有“会话级检视器”策略）。

1. **Tab 类型（`InspectorTab`）**：
   - **固定 Tab（不可关闭，始终在左侧按序展示或紧凑图标+短名排列）**：
     - `changes`：`ChangesPane`（精简为纯文件清单，移除原底部内嵌 `diffView`；点击文件打开或聚焦对应 `diff(path)` Tab）
     - `context`：`ContextPane`（实时 Context %、token/cost 统计、模型、队列、扩展状态与兼容性提示）
     - `tree`：`TreePane`（基于 `SessionTreeBuilder` 渲染树状历史与当前 `leafId` 标记，接入 `pi-rs` `navigate_tree` RPC 支持**原地跳叶切分支 + 分支摘要生成 UI**，详见 §5.3.4）
   - **动态 Tab（可关闭，位于固定 Tab 右侧分割线后，横向可滚动）**：
     - `file(path: String)`：可编辑源码 Tab（`CodeEditSourceEditor`），记住最近定位行号（`line: Int?` 触发滚动与高亮）。
     - `diff(path: String, source: DiffSource)`：自研 Diff 审查 Tab（支持 Working Tree / Staged / Session Write 来源切换）。
     - `tool(itemId: String)`：工具调用产物 Tab（命令输出 / 读取快照 / 通用 JSON）。
   - **通知面板**：点击中栏头部铃铛切换到 `NotificationsPanel`（**替代 Tab 栏作为 bell-owned 视图**，不占用第 4 个固定 Tab 槽位，维持右上角「铃铛与检视器开关互斥高亮」— *我们的工程决策*）。
2. **去重与聚焦规则**：
   - 再次点击同一个 `file(path)`（即使行号不同）不重复开新 Tab，而是复用现有 Tab 并滚动高亮到新行号。
   - 再次点击同一个 `diff(path)` 或 `tool(itemId)` 同样复用并激活已有 Tab。
   - 关闭当前激活 Tab 时，自动回退到相邻 Tab；无动态 Tab 时回退到最近使用的固定 Tab（默认 `changes`）。
3. **快捷键与交互**：
   - 点击文件 tab 上脏点/关闭按钮：若 `CodeEditSourceEditor` 有未保存修改，弹出轻确认（「保存」/「丢弃更改」/「取消」）。
   - 右栏获得焦点时，`⌘W` 关闭当前动态 Tab（固定 Tab 不可关闭）；右栏 Tab 支持右键「关闭」、「关闭其他」、「在 Finder 中显示」、「复制相对路径」。
   - 在 `ChangesPane` 点击某文件：主点击打开 `diff(path)` Tab；提供行内小图标或右键「编辑文件」直开 `file(path)` Tab；在 `diff` 与 `file` 之间顶部提供一键互切按钮。

4. **`Tree` Tab：`navigate_tree` 原地切换与分支摘要（用户已确认选 C）**：
   - 在 `PiCode/Models/RPCModels.swift` 新增 `navigate_tree` 命令（对齐 `pi-rs/crates/pi-rpc/src/rpc.rs:28-33,108-116,766-800` 线上协议）：
     - `type: "navigate_tree"`
     - `entryId: String`
     - `summarize: Bool`
     - `customInstructions: String?`
     - `replaceInstructions: Bool`
     - `label: String?`
     - 响应 `{ "cancelled": Bool }`。
   - **交互流**：
     - `TreeNodeRow`（非当前叶节点）提供「切换到此节点」（直发 `summarize: false`）与「切换并生成分支摘要…」（弹出轻 Sheet/Popover：勾选/填写 `customInstructions`、可选 `replaceInstructions` 开关、可选节点 `label`）；执行前要求 `!runtime.isBusy`，切换成功后刷新 `get_state` / `get_messages` / `get_entries` / `get_tree` 并更新 `leafId`。
     - 修正既有 bug：将 `TreeNodeRow` 右键菜单中的「Fork from This Message」收紧到仅 **`user` 消息**（与 `pi-rs` `fork` 契约对齐），不再对 assistant/tool 等任意 `entry.type == "message"` 暴露必然失败的菜单项。
     - 同步更新 `TreePane` 顶部旧文案（移除已过时的 `"Read-only: Pi's /tree navigation is TUI-only"`）。

---

### 5.4 `CodeEditSourceEditor` 可编辑文件体验

**模块边界**：仅 `PiCode/Features/Inspector/` 导入 `CodeEditSourceEditor`；纯缓冲状态模型 `SharedDocumentStore` 放 `PiCode/Services/` 或 `App/`（零三方依赖）。

1. **全应用共享缓冲与保存（用户已确认选 A）**：
   - `SharedDocumentStore`（挂载于 `AppState`）以**规范文件绝对路径**（`CanonicalPath.of(path)`）为键管理打开的 `DocumentBuffer`（`text`、`savedSnapshot`、`diskMtime`/`contentHash`、`isDirty`、`hasExternalConflict`、`openReferrerTabs`），跨会话打开同一文件实时共享同一份缓冲和脏状态。
   - 使用 `SourceEditor`（配合 `SourceEditorConfiguration` 与语言映射：复用/映射项目扩展名到 `CodeEditLanguages` 语言定义，未知扩展名回退纯文本）；主题随 `AppTheme` 明暗外观动态切换，字体对齐 `Typography.inspectorCode`（`12pt` 等宽）。
   - 文件加载走异步读取 + 大文件保护（默认超过 `2 MB` 或疑似二进制文件降级为只读提示 +「在外部编辑器打开」）。
   - **保存与淘汰保护**：`isDirty` 时对应 Tab 标题右侧显示小圆点；按 `⌘S`（或点工具栏保存图标）原子写回磁盘，更新 `savedSnapshot` 并异步触发关联活跃控制器刷新 Git 变更与 Diff。
   - `AppState.pruneControllers(limit: 4)` 回收会话控制器时**不销毁** `SharedDocumentStore` 中的任何脏缓冲；关闭某个文件的最后一个打开 Tab、删除会话前（若仅该会话引用且为脏）、或应用退出（`applicationShouldTerminate`）时，统一弹出「保存 / 丢弃更改 / 取消」确认。
2. **外部修改并发防护（针对 `pi-rs` 正在编辑同文件）**：
   - 在 `PiSessionController` 收到 `edit`/`write` 工具完成或 `refreshGit()` 时（以及窗口重新激活、Tab 切回前台时），检查当前打开且可见的 `DocumentBuffer` 的磁盘修改时间 / 内容哈希：
     - **干净状态（`!isDirty`）**：静默热重载磁盘最新内容并保留滚动位置。
     - **脏状态（`isDirty`）**：**绝不静默覆盖**，在编辑器顶部展示 slim 冲突提示条（「磁盘文件已被外部修改」+「重新加载」/「保留我的编辑」）。

---

### 5.5 自研 Diff 审查与行级批注一键回传 Composer

继续使用 `InspectorArtifactRendering.parseDiff(_:)`（`GitDiffLine`），**不**在 `CodeEditSourceEditor` 内硬塞 Diff 批注。

1. **Unified / Split 双视图**：
   - 顶栏提供 `[Unified | Split]` 切换按钮及「在文件中编辑」跳转按钮。
   - **Unified**：单列行号（旧/新双栏等宽数字）+ `+`/`-` 着色（低饱和度 Zed 风格绿/红背景，不刺眼）。
   - **Split**：在右栏宽度 ≥ `560pt` 时将同一 hunk 的删除与新增行配对并排展示；宽度不足自动回退 Unified 并保持用户偏好记录。
   - **Git 状态与三种 `DiffSource` 契约（*我们的工程决策*）**：
     - 修正 `GitStatusService.parsePorcelain`（`PiCode/Services/GitStatusService.swift:149-156`）：当同一文件同时存在暂存与未暂存修改时，分别暴露 `hasStagedChanges` 与 `hasUnstagedChanges`，避免被压成单一 `isStaged: true`。
     - **未跟踪新文件（Untracked）**：对于 UTF-8 文本且小于 `maxDiffBytes` 的未跟踪文件，合成全 `+` 新增行 Diff（便于审查和行级批注）；二进制或超限文件继续提示无文本 Diff。
     - **`Session Write` 来源**：按时间顺序拼接 `allBaseItems` 中该文件历次 `edit`/`write` 的 patch/diff（带「第 k 次修改」轻量分隔头），不丢失中间变更且无需额外维护会话前快照。
2. **行级批注草稿池（`DiffReviewComment`）**：
   - 每条批注结构：`id: UUID`、`filePath: String`（相对项目根）、`source: DiffSource`（`.workingTree | .staged | .sessionWrite`）、`side: .old | .new | .context`、`lineNumber: Int`、`linePreview: String`（单行截断 ≤ 120 字符）、`body: String`。
   - 批注保存在会话级状态（`controller.diffComments: [DiffReviewComment]`），切换 Tab 或刷新 Diff 时不丢失（按 `filePath + source + side + lineNumber` 锚定，切换 `Working Tree` / `Staged` 不会误判失效；若对应行已消失则归入文件顶部「已失效/未锚定批注」以便查看或删掉）。
   - 交互：悬停任意 Diff 行左侧/右侧出现轻量 `+` 图标 → 点击在该行正下方内联展开小型批注输入框（`Return` 提交或 `⌘Return` 保存，`Esc` 取消），已批注行持续折叠/展开显示简洁批注卡片（支持编辑、删除）。
3. **一键回传 Composer**：
   - 当 `diffComments` 非空时，右栏底部出现克制的浮条：`N 条批注待发送  [清空]  [填入输入框]`（同时在 `Changes` Tab 标题旁显示极小计数徽章）。
   - 点击 **「填入输入框」** 后，将批注按文件与行号排序格式化为结构化 Markdown 块，例如：

     ```markdown
     请根据以下 Diff 审查意见修改：

     - `PiCode/Features/Inspector/InspectorView.swift:42`（`let foo = bar`）：这里改成弱引用避免循环引用
     - `PiCode/Shared/UI/AppTheme.swift:88`：适当降低胶囊底色透明度
     ```

   - **严格不自动发送**：仅写入/追加至 Composer 当前草稿（`controller.composerPrefill` 或追加到既有草稿末尾并用空行隔开）并聚焦 Composer，由用户决定补充说明、核对后再按发送。成功填入后提供轻量提示并询问或默认保留可清空（*我们的工程决策*：填入成功即清空已消费的批注池，同时支持 toast「撤销」恢复，避免重复发送）。

---

### 5.6 底部 `TerminalPanel` 升级（`SwiftTerm` 真实 PTY + `Pi bash` 轻切换）

**模块边界**：仅 `PiCode/Features/Session/`（可新增 `PTYTerminalView.swift` / `TerminalSessionManager.swift`）导入 `SwiftTerm`。

1. **双模式切换**：
   - `TerminalPanel` 顶部细条左侧放置轻量分段切换：`Shell`（默认）| `Pi bash`；右侧保留 `+`（新建 shell 标签，最多可开多个并行 shell tab 或先支持轻量多 tab 列表）、`Open in Terminal`（系统终端逃生门）与关闭按钮 `×`。
   - `Pi bash` 模式完整复用既有 `TerminalPane`（命令经 `pi-rs` `bash` RPC 执行并写入当前会话记录）。
   - `Shell` 模式嵌入 `SwiftTerm.LocalProcessTerminalView`（经 `NSViewRepresentable` 封装，`@MainActor` `Coordinator` 满足 Swift 6 严格并发）。
2. **PTY 启动与环境**：
   - 读取用户 `$SHELL`（回退 `/bin/zsh`），以 login shell 模式（`-l`）在 `controller.projectPath` 工作目录下启动，继承登录环境与 `TERM=xterm-256color`。
   - 终端配色跟随 `AppTheme` 明暗外观（深色背景 `#181818` 与中栏无缝融合，浅色使用干净浅底与高对比前景）。
3. **生命周期与防孤儿进程（独立 `TerminalSessionManager` — *我们的工程决策*）**：
   - 在 `AppState` 下新增独立的 `TerminalSessionManager`（按 `controllerKey` 懒创建与持有 `LocalProcessTerminalView` 实例，避免 unopened/未开终端的会话白占 PTY）。
   - **与 `PiSessionController` 解耦**：`AppState.pruneControllers(limit: 4)` 回收闲置 `pi` RPC 控制器或 `PiSessionController.restart()`（如 trust / provider 变更）时，**绝不销毁或重启**正在运行中的 PTY（dev server、`cargo watch` 等保持存活）。
   - **切换会话**：`TerminalPanel` 通过身份稳定的容器挂载/复用目标 `controllerKey` 的 PTY 视图，切走不杀进程。
   - **彻底停止**：仅在用户显式关闭/重启该 Shell、删除对应会话、或 `applicationWillTerminate` 时调用 `stopProcess()`（`dismantleNSView` 仅做视图卸载，不杀死仍归 `TerminalSessionManager` 托管的存活 PTY）。
   - **异常退出**：Shell 退出时在底部显示克制的一行状态条（`Shell exited (code N)` + `Restart` 按钮）。
4. **快捷键冲突防护**：
   - 当焦点在 `SwiftTerm` 内时，`Ctrl+C`、`Ctrl+D`、`Ctrl+R`、`Up/Down` 等完全交给 PTY；应用级全局开关 `⌃\``（显示/隐藏底部面板）与 `⌘K` / `⌘.` 需确保按需透传或明确规则（`⌃\`` 永远可收起面板）。

---

### 5.7 `UNUserNotificationCenter` 系统通知与侧栏 Attention 状态

1. **通知服务（`PiCode/Services/SystemNotificationService.swift`）**：
   - 零三方依赖，仅依赖 `UserNotifications`（与 `AppKit` 判定前台活跃态）。
   - 安全检查：仅在 `Bundle.main.bundleIdentifier != nil` 且路径为 `.app` bundle 时调用 `UNUserNotificationCenter.current()`，防止非 bundle 冒烟脚本/测试直接崩在 `UNUserNotificationCenter`。
   - 当用户在设置页打开 `notificationsEnabled`（或首次在已启用态触发）时请求通知授权（`.alert`、`.sound`），若系统拒绝权限则在设置页该行下方展示轻量引导提示与「打开系统设置」按钮。
2. **触发条件与去噪（*我们的工程决策*）**：
   - **单一总开关**：沿用 `PreferencesStore.notificationsEnabled` 作为系统通知总开关（默认 `false`），并将 `SettingsView.swift:238` 文案更新为准确的 `"System notifications for background sessions"`（中文「后台会话系统通知」）；Dock 角标 `AppState.completionBadgeCount` 保持独立不受该开关控制（延续既有行为）。
   - **不打扰准则**：如果 `NSApp.isActive` 且目标会话就是当前 `state.selectedSessionKey`，**不弹系统通知**。
   - **触发事件**（均需满足非活跃/非当前会话）：
     - 回合完成：必须同时满足 **耗时 ≥ `5s` 且处于后台/非当前会话**（修复原先 `或` 导致的死条件，避免短问短答刷屏）；
     - 回合失败 / 连接意外断开 / 重试耗尽：立即通知；
     - 出现需要用户交互的扩展对话框（`select` / `confirm` / `input` / `editor`）：立即通知。
   - **通知正文**：标题为项目名（或会话名），副标题/内容为简短状态摘要（不把大段源码或潜在敏感输出塞进系统通知横幅）。
   - **点击直跳**：`userInfo` 携带 `controllerKey`，实现 `UNUserNotificationCenterDelegate`（通过 `PiCodeApp` 的 `NSApplicationDelegateAdaptor` 挂载），点击后 `NSApp.activate` 并切到对应会话（若为扩展弹窗则自动把焦点带到该弹窗）。
3. **侧栏极简 Attention 状态点（参考 cmux — *我们的工程决策*）**：
   - 为会话控制器记录轻量状态集合 `SessionAttention`（`.none` / `.unreadDone` / `.needsInput` / `.failed`），与前导 `11pt` 槽位严格按优先级显示（不位移标题）：
     1. **`.needsInput`（极小琥珀圆点）** — 最高优先级，即使会话仍在运行（扩展弹窗在回合内到达），也**替代 spinner** 显示，提示正在等待人工处理；
     2. **运行中（spinner）** — 正常执行中；
     3. **`.failed`（极小红点）** — 后台失败；
     4. **`.unreadDone`（极小蓝/中性亮点）** — 后台完成且未查看，切到该会话时自动清零。
   - **次级微信息**：仅针对**内存里活跃的控制器**（阶段 2 不扩展 `SessionCatalogDatabase` 持久化 `+/-`），在静止/选中态右侧低调显示相对时间或 `+N -M` 微统计；鼠标悬停时让位给既有右侧 `...` 与垃圾桶按钮（避免 `44pt` 覆盖冲突）。同步更新 `Tools/SmokeTest/run-sidebar-align.sh` 中对时间戳与槽位断言，保留字重和对齐不变量。

---

### 5.8 美术与交互降噪令牌（`AppTheme.swift` + `Typography.swift`）

延续 Codex 骨架，向 **Linear / T3 Code / Zed / CodeEdit** 的安静原生质感靠拢：

| 视觉项 | 当前基线 | 阶段 2 调整目标 |
| :--- | :--- | :--- |
| **深色背景阶梯** | `background: #181818`, `elevated: #212121`, `composerFill: #343434`（跨度偏硬） | 收敛 Composer 与 elevated 的对比跳变（例如深色 `background: #171717` / `elevated: #1E1E1E` / `composerFill: #262626`），配合顶部极淡 `1px` 内高光白边（`alpha 0.06–0.08`）和柔和投影，层次更细腻 |
| **Inline code 胶囊** | `inlineCodeFill: #303030` 实色块，密集列表抢视线 | 改为低透明度微填充（深色 `white alpha 0.07`、浅色 `black alpha 0.05`）+ 微细 `1px` 或无描边 + 紧凑水平 padding，并把 inline code 前景稍微柔和（`primary.opacity(0.90)`），不喧宾夺主 |
| **Composer 提示色** | 左下角 `Full access` 常亮橙色 | 默认态改为中性灰低调图标+文字；仅在**需要用户操作或异常态**（未信任/等待审批/出错/重试/上下文 ≥ 80%）点亮琥珀/红/蓝色 |
| **Context 常驻指示** | 藏在未挂载的 `ContextPane` 里 | 在 Composer 工具栏低调放置极细小圆环 + 百分比（如 `24%`），≥ 80% 变琥珀色；点击直切右栏 `Context` Tab |
| **Diff 着色** | 默认高饱和红绿 | 采用低饱和度背景（Zed 风格），文字保持主前景色确保代码可读性 |

---

## 6. 留给实现阶段自主决断的事项（What's Left to the Builder）

以下工程细节由实现阶段依据真实编译与运行表现拍板，无需再次确认：
- `gonzalezreal/textual`、`CodeEditApp/CodeEditSourceEditor`、`migueldeicaza/SwiftTerm` 具体锁定的最新 Swift 6.0 / Xcode 27.3 兼容 tag/revision，以及 `TEXTUAL_ENABLE_TEXT_SELECTION` 编译标志是否需要显式开启。
- `AppTheme.swift` 深色灰阶与 inline code 透明度的微调最终色值（需在真实深浅双色截图下目视校核对比度）。
- 长代码块折叠的精确行数阈值（默认建议 `24` 行，可根据排版观感微调至 `20–30`）。
- 底部 `TerminalPanel` 中 `Shell` 模式是否首版即支持多个内部 PTY tab 或单 PTY + `+` 扩展预留（最少必须支持单会话独立 `Shell` PTY + `Pi bash` 切换）。
- 右栏 `SessionTreePane` 的树缩进像素、节点摘要截断长度与图标细节，以及 `DiffReviewComment` 撤销填入 Toast 的展示时长。
- `Tools/SmokeTest/` 新增与升级的测试脚本组织方式（必须保持零第三方依赖，可独立 `swiftc` 跑服务/模型/Diff 批注格式化/通知判定纯逻辑单测）。

---

## 7. 验收标准（Definition of Done）

1. **构建与边界**：
   - `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build` 在 Swift 6.0 / macOS 27.0 下零 error 编译通过，保留 `DEVELOPMENT_TEAM = 86R6A58X39`、`PBXFileSystemSynchronizedRootGroup` 与 `PreviewSupport.swift`。
   - `Textual`、`CodeEditSourceEditor`、`SwiftTerm` 严格隔离在对应 `Features/` 子目录，`Tools/SmokeTest/` 下纯 `swiftc` 冒烟脚本（含新增的 Diff 批注格式化、外部文件冲突判定与通知策略单测）全部通过。
2. **Markdown（`Textual`）**：
   - 流式输出、未闭合代码块、表格、任务列表、`picode://file?path=...&line=...` 点击跳转右栏并定位行号、代码块折叠/复制、Debug & Release 划词复制全部正常。
3. **右栏多 Tab + `CodeEditSourceEditor` + 自研 Diff 批注**：
   - 固定 `Changes` / `Context` / `Tree` 三个 Tab 可用（`Tree` 接入 `pi-rs` `navigate_tree` 支持原地切分支与可选分支摘要生成，`Fork` 仅对 user 消息开放）；`Notifications` 由右上角铃铛互斥切换；动态文件/Diff/工具 Tab 可多开、去重聚焦、关闭（含 `⌘W`）。
   - `CodeEditSourceEditor` 使用全应用共享 `SharedDocumentStore`，支持语法高亮编辑、脏圆点、`⌘S` 保存并刷新 Git；`pruneControllers` 不丢脏缓冲，关闭最后脏 Tab / 删除会话 / `⌘Q` 退出均有保存确认；外部修改文件时干净状态热重载、脏状态弹出冲突条不丢改动。
   - Diff 支持 Unified / Split（含窄屏宽度钳制保护）、未跟踪文本文件全新增预览、同时存在暂存/未暂存双态文件以及按时间顺序展示 `Session Write` 历次 patch；行级 `+` 添加/编辑/删除批注按 `(filePath, source, side, lineNumber)` 锚定并聚合显示；点击「填入输入框」正确格式化注入 Composer（**不自动发送**）并支持撤销恢复。
4. **底部 `SwiftTerm` 双模终端**：
   - 默认 `Shell` PTY 可运行交互命令（如 `vim`/`top`/`htop`/彩色输出）且工作目录正确；切换 `Pi bash` 仍走 `pi-rs` `bash` RPC 并记录进会话。
   - 由独立 `TerminalSessionManager` 托管：切换会话、触发 `pruneControllers(limit: 4)` 或 `restart()` 均不杀死运行中的 PTY；显式关闭/删除会话/退出应用后无孤儿 shell 子进程（通过进程检查验证）。
5. **系统通知与侧栏 Attention**：
   - 前台观看当前活跃会话时不弹系统通知；后台回合完成（耗时 ≥5s 且非活跃/非当前会话）、报错与等待扩展弹窗（立即）时正常推送 `UNUserNotificationCenter` 通知并可点击直跳；Dock 角标保持独立；侧栏 `11pt` 前导槽位严格按 `.needsInput > spinner > .failed > .unreadDone` 展示并在切回后自动清除。
   - 权限被拒时设置页给出清晰状态提示与系统设置入口；`run-sidebar-align.sh` 对齐/字重回归通过。
6. **视觉降噪与双语本地化**：
   - 深浅双外观截图核验通过：inline code 胶囊柔和不抢正文、Composer 默认提示色中性收敛、Context % 小指示正常联动、Diff 低饱和易读、侧栏无跳动对齐。
   - 所有新增与修改的用户可见文案在 `Localizable.xcstrings` 的 `en` 与 `zh-Hans` 下完整覆盖且支持应用内即时语言切换。
