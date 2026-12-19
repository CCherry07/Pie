# Pie（PiCode）面向 `pi-rs` 的 macOS 工作台重构 — 阶段 2 实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 为 `Pie`（PiCode）一次性补齐 `Textual` 流式 Markdown、多 Tab 右栏工作区（固定 `Changes` / `Context` / `Tree` + 动态 `CodeEditSourceEditor` 可编辑文件、自研 Unified/Split Diff 行级批注与工具产物）、底部双模式 `SwiftTerm` 真实 PTY 终端、`UNUserNotificationCenter` 系统通知与侧栏 Attention 状态点，以及面向 Linear/Zed/Codex 基准的视觉降噪。

**Architecture:** 延续阶段 1 的严格依赖隔离原则：`PiCode/Models/`、`PiCode/Harness/`、`PiCode/Services/`、`PiCode/Shared/` 维持零第三方依赖（兼容 `Tools/SmokeTest/` 独立 `swiftc` 测试），承载 `SharedDocumentStore`（全应用共享缓冲）、`InspectorWorkspace`、`DiffReviewModels`、`SystemNotificationService`、`MarkdownFileLinkPreprocessor` 与 `navigate_tree` RPC 契约；三个新 SPM 库严格限定在对应 `Features/` 子目录（`Textual` → `Conversation/`、`CodeEditSourceEditor` → `Inspector/`、`SwiftTerm` → `Session/`）；`TerminalSessionManager` 与 `SharedDocumentStore` 均挂在 `AppState` 下，独立于 `pruneControllers(limit: 4)` 与 `controller.restart()` 生命周期。

**Tech Stack:** Swift 6.0、SwiftUI + AppKit、macOS 27.0 SDK（Xcode 27.3）、`UserNotifications`、`gonzalezreal/textual`（SPM）、`CodeEditApp/CodeEditSourceEditor`（SPM）、`migueldeicaza/SwiftTerm`（SPM）、`krzyzanowskim/STTextView`（既有 SPM）、`Localizable.xcstrings`（`en` + `zh-Hans`）、`pi-rs` CLI（`--mode rpc`）。

**Spec:** [docs/superpowers/specs/2026-12-19-pie-pirs-stage2-design.md](../specs/2026-12-19-pie-pirs-stage2-design.md)

## Global Constraints

- 平台与并发基线：`MACOSX_DEPLOYMENT_TARGET = 27.0`、`SWIFT_VERSION = 6.0`（Xcode 27.3），`xcodebuild` Debug 与 Release 均零 error 编译通过。
- 工程完整性：保留 `PiCode.xcodeproj/project.pbxproj` 中的 `DEVELOPMENT_TEAM = 86R6A58X39`、`PBXFileSystemSynchronizedRootGroup` 结构及 `PiCode/App/PreviewSupport.swift`。
- 严格 SPM 隔离：`gonzalezreal/textual` 仅允许在 `PiCode/Features/Conversation/` 导入；`CodeEditApp/CodeEditSourceEditor` 仅允许在 `PiCode/Features/Inspector/` 导入；`migueldeicaza/SwiftTerm` 仅允许在 `PiCode/Features/Session/` 导入。`PiCode/Models/`、`PiCode/Harness/`、`PiCode/Services/`、`PiCode/Shared/` 必须零第三方依赖。
- 运行时边界：不跨仓库修改 `pi-rs` 源码；不魔改 `CodeEditSourceEditor` 实现 Diff 批注；不引入 `Luminare` / `KeyboardShortcuts` / `MenuBarExtraAccess` / `Sparkle`；不做 Git Worktree、Checkpoint 或 Commit/Push/PR 写闭环。
- 安全性红线：Diff 行级批注填入 Composer 后绝不自动发送；外部文件变动绝不静默覆盖脏缓冲；非 `.app` bundle 环境调用 `SystemNotificationService` 不得崩溃；退出应用后不得残留孤儿 shell 子进程。
- 双语与视觉基线：所有新增/修改用户可见文案同步更新 `PiCode/Localizable.xcstrings`（`en` + `zh-Hans`）并通过 `Tools/SmokeTest/run-localization.sh`；深浅双外观均符合 Codex 骨架 + Linear/Zed 降噪原则。

## Review Focus

1. **脏缓冲并发冲突与退出保护**：用户正在 `CodeEditSourceEditor` 编辑某文件（`isDirty == true`）时，`pi-rs` 通过 `edit`/`write` 改写了同一磁盘文件，随后用户切回 Tab 或按 `⌘Q` 退出；预期保留本地脏编辑并弹出顶部冲突条（`Reload` / `Keep mine`），`⌘Q` 弹出 `Save / Discard / Cancel`，绝不静默覆盖或丢改动（Task 1 与 Task 8 测试/验证覆盖）。
2. **后台扩展弹窗优先级 + `pruneControllers(limit: 4)` 下的 PTY 存活**：后台会话在运行中到达扩展弹窗（`select`/`confirm`），同时另一会话运行 `dev server` PTY 并打开第 5 个会话触发 `pruneControllers(limit: 4)`；预期侧栏 `11pt` 前导槽位以 `.needsInput` 琥珀点替代 spinner 并立即发送系统通知，`dev server` PTY 进程不被杀死（Task 1、Task 5 与 Task 9 验证覆盖）。
3. **裸 `path:line` 预处理边界与流式代码块稳定性**：流式输出同时包含围栏代码块（内有 `Sources/Ignored.swift:9`）、行内代码（`` `Sources/AlsoIgnored.swift:3` ``）、正文裸路径（`Sources/Hit.swift:42`）以及未闭合代码围栏；预期仅正文中的 `Hit.swift:42` 被转为 `picode://file?path=Sources/Hit.swift&line=42`，代码块与行内代码保持原样，且流式未闭合长代码块不抖动折叠（Task 7 测试覆盖）。
4. **双态 Git 文件与跨 `DiffSource` 批注锚定**：同一文件同时有暂存与未暂存修改，且用户在 `Working Tree` 与 `Staged` 下各添加一条批注；预期 `parsePorcelain` 同时标记 `hasStagedChanges` 与 `hasUnstagedChanges`，切换来源不误判另一来源批注失效，点击「填入输入框」合并并标注来源/行号/代码引用且不自动发送（Task 1 与 Task 4 测试覆盖）。
5. **`Tree` 节点操作守卫与非 bundle 通知安全**：对 assistant/tool 消息右键不得出现必然失败的 `Fork` 菜单；`navigate_tree`（含 `summarize: true` 与 `customInstructions`）执行前须校验 `!runtime.isBusy`；在独立 `swiftc` 冒烟脚本（无 `.app` bundle）中调用 `SystemNotificationService` 不得崩溃（Task 1、Task 3 与 Task 10 测试覆盖）。

---

## File Structure

| 区域 | 变更类型 | 文件路径 | 职责 |
| :--- | :--- | :--- | :--- |
| 零依赖模型与服务 | Modify | `PiCode/Services/GitStatusService.swift` | `parsePorcelain` 暴露 `hasStagedChanges`/`hasUnstagedChanges`、未跟踪 UTF-8 文本合成全 `+` Diff |
| 零依赖模型与服务 | Modify | `PiCode/Models/Project.swift`、`PiCode/Models/RPCModels.swift` | `GitFileChange` 双态字段、`navigate_tree` 命令与响应解码、`SessionAttention` 枚举 |
| 零依赖模型与服务 | Create | `PiCode/Models/DiffReviewModels.swift` | 迁移纯值类型 `GitDiffLine`，新增 `DiffSource`、`DiffReviewComment`、锚定匹配与 `DiffCommentFormatter`、`SessionWriteDiffBuilder`、`SplitDiffRow` |
| 零依赖模型与服务 | Create | `PiCode/Services/SharedDocumentStore.swift` | 按 `CanonicalPath` 全应用共享的 `DocumentBuffer`、原子保存、外部 mtime/hash 冲突判定 |
| 零依赖模型与服务 | Create | `PiCode/Models/InspectorWorkspace.swift` | `InspectorTab`（固定 `changes`/`context`/`tree` + 动态 `file`/`diff`/`tool`）、去重聚焦与回退 |
| 零依赖模型与服务 | Create | `PiCode/Services/SystemNotificationService.swift` | 纯决策谓词、`.app` bundle 安全守卫、`UNUserNotificationCenter` 授权与发送封装 |
| 视觉令牌与 Composer | Modify | `PiCode/Shared/UI/AppTheme.swift`、`PiCode/Features/Composer/ComposerView.swift`、`PiCode/Features/Composer/ComposerContextStrip.swift` | 深色灰阶阶梯、`inlineCodeFill` 降噪、低饱和 Diff 令牌、默认提示色中性化、`ctx XX%` 指示环 |
| 右栏多 Tab / Tree / 批注 | Modify | `PiCode/App/AppState.swift`、`PiCode/Features/Session/PiSessionController.swift`、`PiCode/Features/Root/RootView.swift` | 挂载 `sharedDocuments` / `terminalSessions` / `inspectorWorkspaces`、`navigateTree` RPC、宽度动态钳制、`diffComments` 撤销消费 |
| 右栏多 Tab / Tree / 批注 | Modify | `PiCode/Features/Inspector/InspectorView.swift`、`PiCode/Features/Inspector/InspectorPanes.swift`、`PiCode/Features/Inspector/InspectorArtifactTypes.swift` | 多 Tab 栏、精简 `ChangesPane`、挂载 `ContextPane`、升级 `TreePane`（`navigate_tree` + 分支摘要弹窗 + 仅 user 可 fork）、`Notifications` 铃铛互斥（`InspectorArtifactTypes.swift` 仅保留 `GitDiffLine` 的 SwiftUI 颜色扩展） |
| 右栏多 Tab / Tree / 批注 | Create | `PiCode/Features/Inspector/DiffReviewView.swift`、`PiCode/Features/Inspector/DiffCommentComposer.swift`、`PiCode/Features/Inspector/BranchSummarySheet.swift` | 自研 Unified/Split Diff + 行级批注内联输入与底部汇总条 + 分支摘要生成表单 |
| 通知与侧栏状态点 | Modify | `PiCode/PiCodeApp.swift`、`PiCode/Features/Settings/SettingsView.swift`、`PiCode/Features/Sidebar/SidebarView.swift` | `NSApplicationDelegateAdaptor`（通知点击直跳、退出前脏缓冲确认、退出清理 PTY）、系统通知设置文案与权限引导、`11pt` 前导优先级槽位与微统计 |
| SPM 依赖集成 | Modify | `PiCode.xcodeproj/project.pbxproj` | 接入 `Textual`、`CodeEditSourceEditor`、`SwiftTerm`（保留 `DEVELOPMENT_TEAM`） |
| Markdown 升级 | Create | `PiCode/Shared/Text/MarkdownFileLinkPreprocessor.swift` | 围栏/行内代码感知的裸 `path:line` 自动链接预处理器（零三方依赖） |
| Markdown 升级 | Modify | `PiCode/Features/Conversation/MarkdownView.swift`、`PiCode/Features/Conversation/TranscriptRowView.swift`、`PiCode/App/DebugRenderBench.swift` | `Textual.StructuredText` + `PiCodeBlockStyle`（折叠/复制/流式稳定）+ `picode://` + `.textual.textSelection(.enabled)`，清理无引用旧渲染器 |
| 可编辑代码 Tab | Create | `PiCode/Features/Inspector/CodeEditorTabView.swift` | 唯一导入 `CodeEditSourceEditor` / `CodeEditLanguages`：共享缓冲、主题/语言映射、`⌘S` 保存、大文件/二进制降级、外部冲突条 |
| 底部双模 PTY 终端 | Create | `PiCode/Features/Session/TerminalSessionManager.swift`、`PiCode/Features/Session/PTYTerminalView.swift` | 按 `controllerKey` 懒托管 `SwiftTerm.LocalProcessTerminalView`，login shell、深浅配色、退出状态与重启 |
| 底部双模 PTY 终端 | Modify | `PiCode/Features/Session/TerminalPanel.swift` | `Shell`（PTY）\| `Pi bash`（复用 `TerminalPane`）分段切换与稳定性挂载 |
| 自动化验证与本地化 | Create / Modify | `Tools/SmokeTest/Stage2CoreTest.swift`、`Tools/SmokeTest/run-stage2-core.sh`、`Tools/SmokeTest/RPCSmokeTest.swift`、`Tools/SmokeTest/run-sidebar-align.sh`、`PiCode/Localizable.xcstrings` | 零依赖核心回归、真实 `pi-rs` `navigate_tree` RPC 回归、侧栏对齐回归、双语同步校验 |

---

### Task 1: 零第三方依赖核心模型、协议与纯服务层

**Files:**
- Modify: `PiCode/Models/Project.swift`
- Modify: `PiCode/Models/RPCModels.swift`
- Modify: `PiCode/Services/GitStatusService.swift`
- Modify: `PiCode/Features/Inspector/InspectorArtifactTypes.swift`（将纯值类型 `GitDiffLine` 迁至 `PiCode/Models/DiffReviewModels.swift`，原文件保留其 SwiftUI 渲染扩展）
- Create: `PiCode/Models/DiffReviewModels.swift`
- Create: `PiCode/Models/InspectorWorkspace.swift`
- Create: `PiCode/Services/SharedDocumentStore.swift`
- Create: `PiCode/Services/SystemNotificationService.swift`
- Test: `Tools/SmokeTest/Stage2CoreTest.swift` + `Tools/SmokeTest/run-stage2-core.sh`

**Interfaces:**
- Produces:
  - `GitFileChange`: 新增 `var hasStagedChanges: Bool`、`var hasUnstagedChanges: Bool`（保留 `isStaged` 计算/字段兼容既有调用）
  - `GitStatusService.diff(directory: String, path: String, source: DiffSource, status: GitFileChange.Status) async -> String`（对 `.untracked` 且 UTF-8 文本小于 `maxDiffBytes` 合成全 `+` unified diff）
  - `RPCCommand.navigateTree(entryId: String, summarize: Bool, customInstructions: String?, replaceInstructions: Bool, label: String?)` 与 `PiNavigateTreeResult { let cancelled: Bool }`
  - `enum DiffSource: String, Codable, Hashable, Sendable { case workingTree, staged, sessionWrite }`
  - `struct DiffReviewComment: Identifiable, Equatable, Sendable { id, filePath, source, side, lineNumber, linePreview, body }`
  - `enum DiffCommentFormatter { static func format(_ comments: [DiffReviewComment]) -> String; static func partition(comments: [DiffReviewComment], diffLines: [GitDiffLine], filePath: String, source: DiffSource) -> (anchored: [DiffReviewComment], stale: [DiffReviewComment]) }`
  - `enum SessionWriteDiffBuilder { static func combinedDiff(for path: String, in items: [TranscriptItem]) -> String }`
  - `enum InspectorTab: Hashable, Identifiable, Sendable`（`.changes`, `.context`, `.tree`, `.file(path: String)`, `.diff(path: String, source: DiffSource)`, `.tool(itemId: String)`）及 `struct InspectorWorkspace`（`openTabs`, `activeTab`, `pendingHighlightLine`, `open(_:)`, `close(_:)`, `closeOthers(except:)`, `revealPinned(_:)`）
  - `@Observable @MainActor final class SharedDocumentStore`（`DocumentBuffer` 含 `canonicalPath`, `text`, `savedSnapshot`, `diskMtime`, `diskContentHash`, `isDirty`, `hasExternalConflict`, `isReadOnly`, `readOnlyReason`, `referrerKeys: Set<String>`；方法 `open(path:referrerKey:)`, `updateText(path:text:)`, `save(path:)`, `reloadFromDisk(path:)`, `keepLocalEdits(path:)`, `checkExternalChange(path:)`, `release(path:referrerKey:)`, `dirtyBuffers(forReferrer:)`, `allDirtyBuffers()`）
  - `enum SessionAttention: Int, Comparable, Sendable { case none, unreadDone, failed, needsInput }`
  - `enum NotificationPolicy { static func shouldDeliver(event: NotificationEventKind, enabled: Bool, isAppActive: Bool, isSelectedSession: Bool, turnDuration: TimeInterval?) -> Bool }` + `@MainActor final class SystemNotificationService`

- [ ] **Step 1: 编写失败的独立 `swiftc` 核心单测 `Tools/SmokeTest/Stage2CoreTest.swift` 与运行脚本 `run-stage2-core.sh`**

覆盖断言：
1. `GitStatusService.parsePorcelain("MM foo.swift\0?? new.txt\0")` 返回 `foo.swift` 同时 `hasStagedChanges == true && hasUnstagedChanges == true`，`new.txt` 为 `.untracked`。
2. `GitStatusService.syntheticUntrackedDiff(content: "a\nb\n", path: "new.txt")` 生成带 `@@ -0,0 +1,2 @@`、`+a`、`+b` 的 unified diff；二进制内容返回 `nil`。
3. `SessionWriteDiffBuilder.combinedDiff` 按时间顺序拼接同一文件 2 次 `edit`/`write` 的 patch 并带修改序号头。
4. `DiffCommentFormatter.partition` 仅匹配同 `filePath` + 同 `source` 的有效行号（`Working Tree` 批注在 `Staged` 视图中不被误列为失效）；行号消失后归入 `stale`。
5. `DiffCommentFormatter.format` 输出包含文件路径、来源、行号、截断引用与评论正文的结构化 Markdown。
6. `InspectorWorkspace` 打开重复 `.file(path)` / `.diff(path, source)` 去重并更新 `pendingHighlightLine`；关闭当前动态 Tab 回退到相邻动态 Tab，动态全空回退最近固定 Tab；固定 Tab 调用 `close` 无效。
7. `SharedDocumentStore` 跨两个 `referrerKey` 共享同一 `DocumentBuffer`；脏状态下磁盘内容变化置 `hasExternalConflict = true` 且保留 `text` 不被覆盖；干净状态下自动热重载；`save` 原子写盘并清除 `isDirty`。
8. `NotificationPolicy.shouldDeliver` 验证：前台当前会话全抑制；`enabled == false` 全抑制；`completion` 须 `duration >= 5.0` **且** 后台/非当前会话；`failure` 与 `extensionDialog` 在后台/非当前会话立即触发。
9. `SystemNotificationService` 在无 `.app` bundle 的 `swiftc` 进程中调用请求/发送方法安全 no-op 不崩溃。
10. `RPCCommand.navigateTree` JSON 编码键名精确为 `type: "navigate_tree"`, `entryId`, `summarize`, `customInstructions`, `replaceInstructions`, `label`。

- [ ] **Step 2: 运行 `bash Tools/SmokeTest/run-stage2-core.sh` 验证编译/测试失败**

Expected: FAIL（新类型与方法尚未定义）。

- [ ] **Step 3: 依次实现上述零依赖模型与服务**

按 `Interfaces` 块精确签名实现；`SharedDocumentStore` 磁盘 I/O 使用 `Data.write(to:options:.atomic)` 与 `SHA256`（`CryptoKit` 属系统框架，零三方依赖）或字节比对计算 `diskContentHash`；`GitStatusService` 大文件阈值复用 `maxDiffBytes`（`2 * 1024 * 1024`）；`SystemNotificationService` 仅当 `Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil` 时访问 `UNUserNotificationCenter.current()`。

- [ ] **Step 4: 运行 `bash Tools/SmokeTest/run-stage2-core.sh` 验证通过**

Expected: PASS（全部 10 组断言通过，零三方依赖）。

- [ ] **Step 5: 提交 Task 1**

```bash
git add PiCode/Models/Project.swift PiCode/Models/RPCModels.swift PiCode/Models/DiffReviewModels.swift PiCode/Models/InspectorWorkspace.swift PiCode/Services/GitStatusService.swift PiCode/Services/SharedDocumentStore.swift PiCode/Services/SystemNotificationService.swift PiCode/Features/Inspector/InspectorArtifactTypes.swift Tools/SmokeTest/Stage2CoreTest.swift Tools/SmokeTest/run-stage2-core.sh
git commit -m "feat: add stage 2 core models, shared document store, and notification policy"
```

---

### Task 2: 视觉降噪令牌（`AppTheme`）与 Composer 中性提示 / Context 指示环

**Files:**
- Modify: `PiCode/Shared/UI/AppTheme.swift`
- Modify: `PiCode/Features/Composer/ComposerView.swift`
- Modify: `PiCode/Features/Composer/ComposerContextStrip.swift`
- Modify: `PiCode/Localizable.xcstrings`

**Interfaces:**
- Consumes: `PiSessionController.contextUsagePercent: Double?`、`AppState.openContextInspector()`（或在本任务先预留回调 `onOpenContext: (() -> Void)?`，Task 3 接线）
- Produces:
  - `AppTheme.composerTopHighlight: Color`（深色 `white alpha 0.07` / 浅色 `white alpha 0.6`）
  - `AppTheme.diffAddedFill` / `AppTheme.diffRemovedFill` / `AppTheme.diffAddedAccent` / `AppTheme.diffRemovedAccent`（低饱和 Zed 风格 Diff 配色）
  - 降噪后的 `AppTheme.background`（深色 `#171717`）、`elevated`（`#1E1E1E`）、`composerFill`（`#262626`）、`inlineCodeFill`（深色 `white alpha 0.07` / 浅色 `black alpha 0.05`）

- [ ] **Step 1: 核对 `ComposerView.swift` 与 `ComposerContextStrip.swift` 中 `Full access` 提示色与底栏控件位置**

定位 `Full access` 橙色高亮来源及 `ComposerView` 底部控件行右侧空位。

- [ ] **Step 2: 更新 `AppTheme.swift` 令牌**

收窄深色灰阶阶梯、降低 `inlineCodeFill` 视觉重量、新增 `composerTopHighlight` 与低饱和 Diff 语义色（深浅双外观自适应，保留 `NSColor(name:)` 实现）。

- [ ] **Step 3: 调整 `ComposerView.swift` 默认提示色与增加轻量 Context % 小进度环**

- 默认态 `Full access` 使用中性 `.secondary` 图标与文字，不再常亮橙色；仅在项目未信任/需确认/异常状态点亮语义色。
- 在 Composer 底部工具栏放置紧凑圆环 + 百分比文本（如 `24%`；`contextUsagePercent == nil` 时隐藏）；`< 80%` 用中性灰，`>= 80%` 切换琥珀色；点击调用打开右栏 `Context` Tab 回调（Task 3 正式接线）。
- Composer 容器叠加上沿 `1px` 内高光描边（`AppTheme.composerTopHighlight`）。

- [ ] **Step 4: 补全 `Localizable.xcstrings` 新增文案（`en` + `zh-Hans`）并运行 `xcodebuild` 与 `run-localization.sh`**

Run: `bash Tools/SmokeTest/run-localization.sh` 和 `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`
Expected: PASS & BUILD SUCCEEDED。

- [ ] **Step 5: 提交 Task 2**

```bash
git add PiCode/Shared/UI/AppTheme.swift PiCode/Features/Composer/ComposerView.swift PiCode/Features/Composer/ComposerContextStrip.swift PiCode/Localizable.xcstrings
git commit -m "style: apply stage 2 dark hierarchy, inline code softening, and neutral composer chips"
```

---

### Task 3: 右栏多 Tab 工作区、`ChangesPane` 精简、`ContextPane` 挂载与 `TreePane`（`navigate_tree` + 分支摘要）

**Files:**
- Modify: `PiCode/App/AppState.swift`
- Modify: `PiCode/Features/Session/PiSessionController.swift`
- Modify: `PiCode/Features/Root/RootView.swift`
- Modify: `PiCode/Features/Inspector/InspectorView.swift`
- Modify: `PiCode/Features/Inspector/InspectorPanes.swift`
- Create: `PiCode/Features/Inspector/BranchSummarySheet.swift`
- Modify: `PiCode/Localizable.xcstrings`
- Modify: `PiCode/Features/Composer/ComposerView.swift`（接线 `onOpenContext`）

**Interfaces:**
- Consumes: Task 1 的 `InspectorWorkspace` / `InspectorTab` / `SharedDocumentStore` / `RPCCommand.navigateTree` / `DiffReviewComment` / `SessionAttention`
- Produces:
  - `AppState.sharedDocuments: SharedDocumentStore`
  - `AppState.inspectorWorkspace(for key: String) -> InspectorWorkspace` 与 `openInspectorTab(_ tab: InspectorTab, line: Int?)`、`openContextInspector()`、`closeInspectorTab(_ tab: InspectorTab)`
  - `PiSessionController.navigateTree(entryId: String, summarize: Bool, customInstructions: String?, replaceInstructions: Bool, label: String?) async -> Bool`
  - `PiSessionController.diffComments: [DiffReviewComment]`、`addDiffComment(...)`、`updateDiffComment(...)`、`deleteDiffComment(...)`、`consumeDiffCommentsToComposer() -> Int`、`undoLastConsumedDiffComments()`
  - `PiSessionController.sessionAttention: SessionAttention`、`markAttentionRead()`、`sessionDiffSummary: (additions: Int, deletions: Int)?`

- [ ] **Step 1: 在 `PiSessionController.swift` 接入 `navigateTree`、`diffComments` 池与 `sessionAttention` 状态**

- `navigateTree` 校验 `!runtime.isBusy && !isChangingBranch`，发送 `RPCCommand.navigateTree(...)`；若响应 `cancelled != true`，立即顺序刷新 `getState` / `getMessages` / `getEntries` / `getTree` 并更新 `leafId`。
- `consumeDiffCommentsToComposer()` 用 `DiffCommentFormatter.format` 生成文本，若 `composerPrefill` 或既有草稿非空则空行追加（不覆盖已有输入），记录快照供撤销 Toast 恢复，并清空已消费批注；绝不调用 `sendPrompt`。
- `sessionAttention` 在后台（非活跃或非当前会话）回合完成 / 失败 / 扩展弹窗到达时置位（`needsInput` 在 `activeDialog != nil` 时实时派生优先），`markAttentionRead()` 清空 `.unreadDone` / `.failed`。

- [ ] **Step 2: 在 `AppState.swift` 挂载 `sharedDocuments` 与按 `controllerKey` 索引的 `inspectorWorkspaces`**

- `openInInspector(path:line:)`、`openChangeInInspector(path:)`、`openToolInInspector(id:)` 改为驱动当前会话的 `InspectorWorkspace` 打开/聚焦对应动态 Tab 并关闭 `isNotificationsVisible`；保留铃铛点击互斥切换 `NotificationsPanel`（替代 Tab 栏）。
- 关闭动态 `.file(path)` Tab 前若 `sharedDocuments.isDirty(path)` 且是该文件的最后一个引用 Tab，弹出「保存 / 丢弃更改 / 取消」。

- [ ] **Step 3: 重构 `InspectorView.swift` 为多 Tab 工作区 + 精简 `ChangesPane`**

- 顶部 Tab 栏：左侧固定 `Changes`（带待发送批注计数微徽章）\| `Context` \| `Tree`；细竖线右侧横向可滚动动态 Tab（显示图标、文件名/标题、脏圆点、悬停关闭按钮，右键「关闭 / 关闭其他 / 在 Finder 中显示 / 复制相对路径」）。
- 焦点在右栏时支持 `⌘W` 关闭当前动态 Tab（固定 Tab 不可关闭）。
- `ChangesPane` 移除底部内嵌 `diffView` 与旧 Files 跳转按钮，改为干净文件清单（主点击打开 `diff(path, source)` Tab，行内小按钮或右键「编辑文件」直开 `file(path)` Tab，双态文件分别支持在 Working Tree / Staged 视图查看）。
- 挂载既有 `ContextPane`（并同步刷新其文案与深色令牌）。

- [ ] **Step 4: 升级 `TreePane` 与新建 `BranchSummarySheet.swift`**

- 移除旧文案 `"Read-only: Pi's /tree navigation is TUI-only"`。
- 非当前叶节点提供「切换到此节点」（直发 `summarize: false`）与「切换并生成分支摘要…」（弹出 `BranchSummarySheet`：可填 `customInstructions`、`replaceInstructions` 开关与可选 `label`）。
- 将 `TreeNodeRow` 右键菜单中的「Fork from This Message」收紧到仅 `node.entry.message?.isUser == true`（与 `pi-rs` `fork` 契约一致）。

- [ ] **Step 5: 更新 `RootView.swift` 右栏宽度动态钳制 + `Localizable.xcstrings` 同步**

- `inspectorWidth` 默认 `420pt`，实时按 `max(300, min(720, windowWidth - chromeWidth - 320))` 钳制（确保 `minWidth: 900` 下中栏保留 ≥ `320pt`）。
- 窄窗口下用户显式开启 Split Diff 且右栏宽度 `< 560pt` 时自动收起左侧栏释放空间，仍不足则回退 Unified。

- [ ] **Step 6: 构建与冒烟校验**

Run: `bash Tools/SmokeTest/run-localization.sh && bash Tools/SmokeTest/run-stage2-core.sh && xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`
Expected: 全部 PASS & BUILD SUCCEEDED。

- [ ] **Step 7: 提交 Task 3**

```bash
git add PiCode/App/AppState.swift PiCode/Features/Session/PiSessionController.swift PiCode/Features/Root/RootView.swift PiCode/Features/Inspector/InspectorView.swift PiCode/Features/Inspector/InspectorPanes.swift PiCode/Features/Inspector/BranchSummarySheet.swift PiCode/Features/Composer/ComposerView.swift PiCode/Localizable.xcstrings
git commit -m "feat: add multi-tab inspector workspace, mount Changes/Context/Tree, and wire navigate_tree"
```

---

### Task 4: 自研 Diff 审查视图（Unified / Split）与行级批注回传 Composer

**Files:**
- Create: `PiCode/Features/Inspector/DiffReviewView.swift`
- Create: `PiCode/Features/Inspector/DiffCommentComposer.swift`
- Modify: `PiCode/Features/Inspector/InspectorView.swift`（`.diff` Tab 挂载 `DiffReviewView`）
- Modify: `PiCode/Models/DiffReviewModels.swift`（新增 `SplitDiffRow` 与纯函数 `pairSplitRows(_:)`，保持零 UI/三方依赖，供 `run-stage2-core.sh` 直接测试）
- Modify: `PiCode/Localizable.xcstrings`
- Modify: `Tools/SmokeTest/Stage2CoreTest.swift`（补充 Split 配对测试）

**Interfaces:**
- Consumes: `GitDiffLine`、`DiffSource`、`DiffReviewComment`、`DiffCommentFormatter`、`SessionWriteDiffBuilder`、`PiSessionController` 批注 API、`AppTheme.diff*`
- Produces:
  - `enum DiffLayoutMode: String { case unified, split }`
  - `struct SplitDiffRow: Identifiable, Equatable, Sendable` 与 `DiffCommentFormatter.pairSplitRows(_ lines: [GitDiffLine]) -> [SplitDiffRow]`（位于 `PiCode/Models/DiffReviewModels.swift`）
  - `struct DiffReviewView: View`（顶栏：`Working Tree | Staged | Session Write` 来源切换、`Unified | Split` 切换、「在文件中编辑」跳转、未锚定批注折叠提示、底部 `N 条批注待发送 [清空] [填入输入框]` 浮条）

- [ ] **Step 1: 在 `PiCode/Models/DiffReviewModels.swift` 声明 `pairSplitRows(_:)` 并在 `Stage2CoreTest.swift` 添加失败单测**

验证纯新增、纯删除、成对修改（deletion + addition 对齐到同一行）、hunk 分隔与 metadata 行的配对结果。

- [ ] **Step 2: 运行 `bash Tools/SmokeTest/run-stage2-core.sh` 验证 FAIL**

- [ ] **Step 3: 实现 `pairSplitRows(_:)` 并重跑 `run-stage2-core.sh` 至 PASS**

- [ ] **Step 4: 实现 `DiffCommentComposer.swift` 与 `DiffReviewView.swift`**

- Unified 模式双列等宽行号 + 低饱和 `AppTheme.diffAddedFill` / `diffRemovedFill` 着色。
- Split 模式在可用宽度 ≥ `560pt` 时双栏并排（窄于阈值回退 Unified 并显示 Tooltip）。
- 悬停任意代码行（addition/deletion/context）出现 `+` 按钮，点击在行下内联展开 `DiffCommentComposer`（`⌘Return` 或按钮提交，`Esc` 取消）；已有批注直接内联展示简洁卡片（支持编辑/删除）。
- 底部浮条点击「填入输入框」调用 `controller.consumeDiffCommentsToComposer()`，聚焦 Composer 并弹出带「撤销」按钮的 Toast（调用 `undoLastConsumedDiffComments()` 恢复）；**不自动发送**。
- `InspectorView` 的 `.diff(path, source)` Tab 接入 `DiffReviewView`（`.workingTree`/`.staged` 调 `GitStatusService.diff(..., source:status:)`，`.sessionWrite` 调 `SessionWriteDiffBuilder.combinedDiff`）。

- [ ] **Step 5: 本地化同步 + 构建校验**

Run: `bash Tools/SmokeTest/run-localization.sh && xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`
Expected: PASS & BUILD SUCCEEDED。

- [ ] **Step 6: 提交 Task 4**

```bash
git add PiCode/Features/Inspector/DiffReviewView.swift PiCode/Features/Inspector/DiffCommentComposer.swift PiCode/Features/Inspector/InspectorView.swift PiCode/Models/DiffReviewModels.swift PiCode/Localizable.xcstrings Tools/SmokeTest/Stage2CoreTest.swift
git commit -m "feat: add unified/split diff review with inline annotations to composer"
```

---

### Task 5: 系统通知（`UNUserNotificationCenter`）、退出脏缓冲守卫与侧栏 Attention 状态点

**Files:**
- Modify: `PiCode/PiCodeApp.swift`
- Modify: `PiCode/App/AppState.swift`
- Modify: `PiCode/Features/Settings/SettingsView.swift`
- Modify: `PiCode/Features/Sidebar/SidebarView.swift`
- Modify: `PiCode/Localizable.xcstrings`
- Modify: `Tools/SmokeTest/run-sidebar-align.sh`

**Interfaces:**
- Consumes: `SystemNotificationService`、`NotificationPolicy`、`SharedDocumentStore.allDirtyBuffers()` / `dirtyBuffers(forReferrer:)`、`PiSessionController.sessionAttention` / `sessionDiffSummary`
- Produces:
  - `final class PiCodeAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate`（通知点击回调直跳 `controllerKey`、`applicationShouldTerminate` 检查 `sharedDocuments` 脏缓冲弹窗、`applicationWillTerminate` 预留 `terminalSessions.stopAll()` 钩子）
  - `SidebarView` `SessionRow` 前导 `11pt` 槽位优先级规则：`.needsInput` 琥珀点 > 运行中 spinner > `.failed` 红点 > `.unreadDone` 蓝/中性亮点

- [ ] **Step 1: 在 `PiCodeApp.swift` 挂载 `NSApplicationDelegateAdaptor(PiCodeAppDelegate.self)`**

- `applicationDidFinishLaunching` 绑定 `UNUserNotificationCenter.current().delegate`（仅 `.app` bundle 下执行）。
- `userNotificationCenter(_:didReceive:)` 提取 `userInfo["controllerKey"]`，`NSApp.activate(ignoringOtherApps: true)` 并切换至对应会话。
- `applicationShouldTerminate(_:)` 检查 `state?.sharedDocuments.allDirtyBuffers()`；非空时弹原生 `NSAlert`（`Save All` / `Discard Changes` / `Cancel`），保存失败或用户取消时返回 `.terminateCancel`。
- `applicationWillTerminate(_:)` 预留通知清理钩子（Task 9 接入 `terminalSessions.stopAll()`）。

- [ ] **Step 2: 在 `AppState.swift` 接入通知触发、切换清未读与删会话脏缓冲保护**

- 回合完成 / 失败 / 扩展弹窗到达时调用 `SystemNotificationService`（经 `NotificationPolicy.shouldDeliver` 判重，完成事件传入真实 `turnDuration`；Dock 角标 `completionBadgeCount` 保持独立不变）。
- `open(session:)` 与 `AppState` 激活时清除当前会话 `.unreadDone` / `.failed` 状态。
- `delete(session:)` 前检查仅由该会话引用的脏缓冲，必要时弹保存/丢弃/取消。
- 确认 `pruneControllers(limit: 4)` 不触碰 `sharedDocuments` 中的脏缓冲。

- [ ] **Step 3: 更新 `SettingsView.swift` 系统通知开关文案与被拒状态引导**

- 文案从 `"Notify when a long turn finishes"` 改为 `"System notifications for background sessions"`（中文「后台会话系统通知」）。
- 开启时请求通知授权；若授权状态为 `.denied`，在开关下方展示提示文字及「打开系统设置」按钮（打开 `x-apple.systempreferences:com.apple.Notifications-Settings.extension`）。

- [ ] **Step 4: 升级 `SidebarView.swift` `SessionRow` 前导槽位与静止微统计**

- `11pt` 前导槽位严格按 `.needsInput` > `isRunning`（spinner） > `.failed` > `.unreadDone` 渲染，不移动标题 x 坐标。
- 静止/选中态在右侧显示内存活跃控制器的相对时间或 `+N -M` 微统计（有变更时）；鼠标悬停时隐藏微统计让位给既有 `...` 与垃圾桶按钮。
- 同步更新 `Tools/SmokeTest/run-sidebar-align.sh` 中对时间戳与槽位的断言（保留字重与对齐不变量）。

- [ ] **Step 5: 本地化、侧栏对齐脚本与构建校验**

Run: `bash Tools/SmokeTest/run-localization.sh && bash Tools/SmokeTest/run-sidebar-align.sh && xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`
Expected: 全部 PASS & BUILD SUCCEEDED。

- [ ] **Step 6: 提交 Task 5**

```bash
git add PiCode/PiCodeApp.swift PiCode/App/AppState.swift PiCode/Features/Settings/SettingsView.swift PiCode/Features/Sidebar/SidebarView.swift PiCode/Localizable.xcstrings Tools/SmokeTest/run-sidebar-align.sh
git commit -m "feat: wire UNUserNotificationCenter, quit dirty guards, and sidebar attention dots"
```

---

### Task 6: 集成 3 个 SPM 依赖并做编译基线冒烟（`Textual`、`CodeEditSourceEditor`、`SwiftTerm`）

**Files:**
- Modify: `PiCode.xcodeproj/project.pbxproj`

**Interfaces:**
- Produces: 可在 `PiCode` target 导入的 `Textual`、`CodeEditSourceEditor`（含 `CodeEditLanguages`）、`SwiftTerm` 产品引用

- [ ] **Step 1: 在 `PiCode.xcodeproj` 添加 3 个 `XCRemoteSwiftPackageReference` 并锁定兼容 Swift 6.0 / Xcode 27.3 的具体版本**

- `https://github.com/gonzalezreal/textual` → `Textual`
- `https://github.com/CodeEditApp/CodeEditSourceEditor` → `CodeEditSourceEditor`（以及所需语言包 `CodeEditLanguages`）
- `https://github.com/migueldeicaza/SwiftTerm` → `SwiftTerm`
- 核对 `DEVELOPMENT_TEAM = 86R6A58X39` 与 `PBXFileSystemSynchronizedRootGroup` 未被破坏。

- [ ] **Step 2: 解析 SPM 包并运行基线构建**

Run: `xcodebuild -resolvePackageDependencies -project PiCode.xcodeproj -scheme PiCode && xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`
Expected: 三个包解析成功且工程零 error 编译通过。同时检查 `textual` 源码/Package.swift 是否需要 `TEXTUAL_ENABLE_TEXT_SELECTION` 编译标志以支持 Release 划词复制，并记录结论供 Task 7 使用。

- [ ] **Step 3: 确认零三方依赖泄露并提交 Task 6**

```bash
git diff PiCode.xcodeproj/project.pbxproj | grep -E "DEVELOPMENT_TEAM|PBXFileSystemSynchronizedRootGroup" || true
git add PiCode.xcodeproj/project.pbxproj PiCode.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
git commit -m "chore: add Textual, CodeEditSourceEditor, and SwiftTerm SPM packages"
```

---

### Task 7: 中栏 Markdown 升级（`gonzalezreal/textual` + 裸 `path:line` 预处理器 + 折叠代码块）

**Files:**
- Create: `PiCode/Shared/Text/MarkdownFileLinkPreprocessor.swift`
- Modify: `PiCode/Features/Conversation/MarkdownView.swift`
- Modify: `PiCode/Features/Conversation/TranscriptRowView.swift`（核对 line 289 `MarkdownInlineText`）
- Modify: `PiCode/App/DebugRenderBench.swift`（核对 line 260 `MarkdownParser.parse`）
- Delete（若无剩余外部引用）: `PiCode/Features/Conversation/MarkdownBlockView.swift`、`PiCode/Features/Conversation/MarkdownBlockUtils.swift`
- Modify: `Tools/SmokeTest/Stage2CoreTest.swift`

**Interfaces:**
- Consumes: `Textual`、`PiCodeLinkHandler`、`MarkdownInline.linkingFileReferences(_:)`、`AppTheme.inlineCodeFill`、`Typography.baseSize` / `Typography.codeBlock`
- Produces:
  - `enum MarkdownFileLinkPreprocessor { static func preprocess(_ markdown: String) -> String }`（零三方依赖，围栏代码块 ```` ``` ````/`~~~` 与行内反引号感知，流式未闭合围栏安全）
  - 保留 `MarkdownView(text: String, isStreaming: Bool = false)` 既有签名

- [ ] **Step 1: 在 `Stage2CoreTest.swift` 添加 `MarkdownFileLinkPreprocessor` 失败单测**

断言：
- 正文 `Sources/Hit.swift:42` → `[Sources/Hit.swift:42](picode://file?path=Sources/Hit.swift&line=42)`；
- 围栏代码块内 `Sources/Ignored.swift:9`（含流式**未闭合**围栏）原样保留；
- 行内代码 `` `Sources/AlsoIgnored.swift:3` `` 原样保留；
- 已有 Markdown 链接 `[Foo](https://example.com)` 原样保留不嵌套；
- 100KB 混合文本在合理时间内完成且无异常。

- [ ] **Step 2: 运行 `bash Tools/SmokeTest/run-stage2-core.sh` 验证 FAIL**

- [ ] **Step 3: 实现 `MarkdownFileLinkPreprocessor.swift` 并重跑 `run-stage2-core.sh` 至 PASS**

- [ ] **Step 4: 用 `Textual.StructuredText` 重写 `MarkdownView.swift` 内部实现**

- 若 Task 6 查出 Release 划词需要 `TEXTUAL_ENABLE_TEXT_SELECTION`，同步在 Build Settings 的 `SWIFT_ACTIVE_COMPILATION_CONDITIONS` 补齐。
- 对输入先过 `MarkdownFileLinkPreprocessor.preprocess(text)` 再传入 `StructuredText(markdown:)`，保留 `.handlesPiCodeLinks()` 与 `.textual.textSelection(.enabled)`。
- 自定义 `PiCodeBlockStyle: StructuredText.CodeBlockStyle`：顶部细条含语言标签、折叠/展开按钮、复制按钮（复用 `CopyButton`）；非流式且行数 `> 24` 时默认折叠显示「展开其余 N 行」，`isStreaming == true` 保持展开不抖动；展开状态在视图内按块索引稳定保存。
- Heading 保持 `Typography.baseSize`（仅靠字重区分）、inline code 使用降噪后的 `AppTheme.inlineCodeFill` 与 `primary.opacity(0.90)`。
- 适配 `TranscriptRowView.swift:289` 与 `DebugRenderBench.swift:260`；通过 `grep` 确认无剩余调用后清理旧 `MarkdownBlockView.swift` / `MarkdownBlockUtils.swift` 死文件。

- [ ] **Step 5: Debug 与 Release 双构建验证**

Run: `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -configuration Debug build && xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -configuration Release build`
Expected: 均 BUILD SUCCEEDED。

- [ ] **Step 6: 提交 Task 7**

```bash
git add PiCode/Shared/Text/MarkdownFileLinkPreprocessor.swift PiCode/Features/Conversation/MarkdownView.swift PiCode/Features/Conversation/TranscriptRowView.swift PiCode/App/DebugRenderBench.swift Tools/SmokeTest/Stage2CoreTest.swift
git commit -m "feat: upgrade transcript markdown to Textual with collapsible code blocks and link preprocessor"
```

---

### Task 8: 可编辑代码 Tab（`CodeEditSourceEditor` + 共享缓冲并发防护）

**Files:**
- Create: `PiCode/Features/Inspector/CodeEditorTabView.swift`
- Modify: `PiCode/Features/Inspector/InspectorView.swift`（`.file(path)` Tab 挂载 `CodeEditorTabView`）
- Modify: `PiCode/Features/Session/PiSessionController.swift`（`edit`/`write` 完成及 `refreshGit()` 触发 `sharedDocuments.checkExternalChange`）
- Modify: `PiCode/App/AppState.swift`（窗口重新激活/切回 Tab 时复检外部修改）
- Modify: `PiCode/Localizable.xcstrings`

**Interfaces:**
- Consumes: `CodeEditSourceEditor`、`CodeEditLanguages`、`SharedDocumentStore`、`AppTheme`、`Typography.inspectorCode`
- Produces: `struct CodeEditorTabView: View`（唯一导入 `CodeEditSourceEditor` 的视图文件；支持语言映射、主题自适应、行号定位、`⌘S` 原子保存并触发 `refreshGit()`、`> 2 MB` 或二进制只读降级、外部修改冲突条）

- [ ] **Step 1: 实现 `CodeEditorTabView.swift`**

- 通过 `SharedDocumentStore.open(path:referrerKey:)` 绑定共享缓冲；文件超过 `2 MB` 或含 `\0` 字节时降级为只读提示 +「在外部编辑器打开」。
- 映射常见扩展名到 `CodeEditLanguages.CodeLanguage`（Swift、Rust、TS/JS、Python、Go、JSON、YAML、TOML、Markdown、Shell 等，未知回退 `.default`），字体 `Typography.inspectorCode`，主题跟随深浅外观。
- `⌘S` 与工具栏保存图标执行 `sharedDocuments.save(path:)`，成功后异步刷新当前项目控制器 `refreshGit()`。
- 当 `buffer.hasExternalConflict == true` 时在顶部渲染 slim 冲突提示条（「磁盘文件已被外部修改」+「重新加载」/「保留我的编辑」）。

- [ ] **Step 2: 接线外部修改检查触发点**

- 在 `PiSessionController` 收到 `edit`/`write` 工具完成及 `refreshGit()` 完成后，遍历 `sharedDocuments` 中匹配项目文件的缓冲调用 `checkExternalChange`。
- 在 `RootView`/`AppState` 收到 `NSApplication.didBecomeActiveNotification` 及右栏切回 `.file(path)` Tab 时触发 `checkExternalChange`。

- [ ] **Step 3: 替换 `InspectorView.swift` 中 `.file(path)` 分支并补充本地化**

- [ ] **Step 4: 验证构建与零依赖泄露**

Run: `bash Tools/SmokeTest/run-localization.sh && xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`
Expected: PASS & BUILD SUCCEEDED。

- [ ] **Step 5: 提交 Task 8**

```bash
git add PiCode/Features/Inspector/CodeEditorTabView.swift PiCode/Features/Inspector/InspectorView.swift PiCode/Features/Session/PiSessionController.swift PiCode/App/AppState.swift PiCode/Localizable.xcstrings
git commit -m "feat: add editable CodeEditSourceEditor tabs backed by SharedDocumentStore"
```

---

### Task 9: 底部双模 PTY 终端（`SwiftTerm` + `Pi bash` 轻切换 + 独立 `TerminalSessionManager`）

**Files:**
- Create: `PiCode/Features/Session/TerminalSessionManager.swift`
- Create: `PiCode/Features/Session/PTYTerminalView.swift`
- Modify: `PiCode/Features/Session/TerminalPanel.swift`
- Modify: `PiCode/App/AppState.swift`（持有 `terminalSessions: TerminalSessionManager`；删除会话时调用 `terminate(key:)`）
- Modify: `PiCode/PiCodeApp.swift`（`applicationWillTerminate` 调用 `terminalSessions.stopAll()`）
- Modify: `PiCode/Localizable.xcstrings`

**Interfaces:**
- Consumes: `SwiftTerm.LocalProcessTerminalView`、`TerminalPane`（既有 `Pi bash`）、`AppTheme`
- Produces:
  - `@Observable @MainActor final class TerminalSessionManager`（`session(for key: String, workingDirectory: String) -> ManagedPTYSession`、`restart(key:workingDirectory:)`、`terminate(key:)`、`stopAll()`）
  - `struct PTYTerminalView: NSViewRepresentable`（`@MainActor` `Coordinator` 实现 `TerminalViewDelegate` 与 `LocalProcessTerminalViewDelegate`，`dismantleNSView` 仅卸载视图不杀进程）

- [ ] **Step 1: 实现 `TerminalSessionManager.swift` 与 `PTYTerminalView.swift`**

- 启动 `$SHELL`（回退 `/bin/zsh`）login shell（`-l`），设置 `TERM=xterm-256color`，工作目录为 `workingDirectory`（项目根目录）。
- 深色背景与 `#171717`（`AppTheme.background`）一致，浅色使用高对比浅底。
- 记录 `exitCode: Int32?` 供底部显示 `Shell exited (code N)` 与 `Restart` 按钮。
- 严格只在 `terminate(key:)`、`restart(...)` 与 `stopAll()` 时调用 `stopProcess()`，避免切会话、`pruneControllers(limit: 4)` 或 `controller.restart()` 杀掉运行中的 dev server。

- [ ] **Step 2: 升级 `TerminalPanel.swift` 为 `Shell` \| `Pi bash` 双模式面板**

- 顶部细条左侧分段切换：`Shell`（默认，懒启动 `terminalSessions.session(for:workingDirectory:)`）↔ `Pi bash`（复用既有 `TerminalPane`）；右侧保留重启、`Open in Terminal` 与关闭 `×`。
- 确保 `Ctrl+C`、`Ctrl+D`、`Ctrl+R`、`Up/Down` 等按键透传给 PTY，`⌃\`` 仍可全局收起面板。

- [ ] **Step 3: 在 `AppState.swift` 与 `PiCodeApp.swift` 接线 `terminalSessions` 生命周期**

- 删除会话时调用 `terminalSessions.terminate(key:)`；应用退出 `applicationWillTerminate` 调用 `terminalSessions.stopAll()`；`pruneControllers` 与 `controller.restart()` 绝不触碰 `terminalSessions`。

- [ ] **Step 4: 验证构建与本地化**

Run: `bash Tools/SmokeTest/run-localization.sh && xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`
Expected: PASS & BUILD SUCCEEDED。

- [ ] **Step 5: 提交 Task 9**

```bash
git add PiCode/Features/Session/TerminalSessionManager.swift PiCode/Features/Session/PTYTerminalView.swift PiCode/Features/Session/TerminalPanel.swift PiCode/App/AppState.swift PiCode/PiCodeApp.swift PiCode/Localizable.xcstrings
git commit -m "feat: upgrade bottom TerminalPanel to SwiftTerm PTY with Pi bash toggle"
```

---

### Task 10: 全链路验收、RPC `navigate_tree` 冒烟、依赖边界检查与视觉截图核对

**Files:**
- Modify: `Tools/SmokeTest/RPCSmokeTest.swift`（新增真实 `pi-rs` `navigate_tree` 与 `summarize: true` 回归）
- Verify: 无新增非必要源码改动（仅修复验收发现的问题）

- [ ] **Step 1: 在 `Tools/SmokeTest/RPCSmokeTest.swift` 补齐 `navigate_tree` 冒烟断言**

在既有 loopback `MockOpenAIServer` + 临时隔离 `PI_AGENT_DIR` 流程下验证：产生至少 2 轮分支历史后调用 `navigate_tree`（`summarize: false`）切回旧叶节点再验证 `get_tree` 返回对应 `leafId`；以及 `summarize: true` + `customInstructions` 不报错返回 `cancelled: false`。

- [ ] **Step 2: 跑全套自动化验证命令**

```bash
bash Tools/SmokeTest/run-stage2-core.sh
bash Tools/SmokeTest/run-localization.sh
bash Tools/SmokeTest/run-sidebar-align.sh
bash Tools/SmokeTest/run-composer.sh
bash Tools/SmokeTest/run.sh
```

Expected: 全部 PASS。

- [ ] **Step 3: 核验依赖隔离与工程完整性**

```bash
! grep -rnE "^import (Textual|CodeEditSourceEditor|CodeEditLanguages|SwiftTerm|STTextView)" PiCode/Models PiCode/Harness PiCode/Services PiCode/Shared
grep -n "DEVELOPMENT_TEAM = 86R6A58X39" PiCode.xcodeproj/project.pbxproj
```

Expected: 第一条命令无任何匹配（exit 0）；第二条命中 `DEVELOPMENT_TEAM = 86R6A58X39`。

- [ ] **Step 4: Debug + Release 编译并人工/脚本化视觉与交互冒烟**

- 运行 Debug 与 Release `xcodebuild build` 均零 error。
- 启动构建后的 `PiCode.app` 核验：
  1. 深浅双外观下 inline code 降噪、Composer 默认中性提示色、`ctx XX%` 指示环、Diff 低饱和着色与侧栏 `11pt` 前导状态点（`.needsInput > spinner > .failed > .unreadDone`）。
  2. `Textual` 在 Release 下划词复制、`picode://` 跳转高亮行、流式长代码块不抖动折叠。
  3. `CodeEditSourceEditor` 双会话共享脏缓冲、外部 `pi-rs` 写文件冲突条、`⌘Q` 退出前确认弹窗。
  4. Diff Unified/Split 切换、行级 `+` 批注填入 Composer 不自动发送、撤销 Toast。
  5. `SwiftTerm` 跑 `vim` / `dev server`，切换超过 5 个会话与重启 trust 后 PTY 存活；退出应用后 `pgrep -lf` 检查无孤儿 shell 子进程。
  6. 后台回合（≥5s）/ 失败 / 扩展弹窗推送 `UNUserNotificationCenter` 通知并可点击直跳。

- [ ] **Step 5: 提交 Task 10**

```bash
git add Tools/SmokeTest/RPCSmokeTest.swift
git commit -m "test: add pi-rs navigate_tree RPC smoke coverage for stage 2"
```

---

## Self-Review Check

- **Spec coverage**：§5.2（Textual + 预处理器 + 折叠代码块）→ Task 6/7；§5.3（多 Tab 右栏 + `Changes`/`Context`/`Tree` + `navigate_tree` + 分支摘要 + `Notifications` 互斥）→ Task 1/3；§5.4（`CodeEditSourceEditor` + `SharedDocumentStore` + 并发冲突 + 退出确认）→ Task 1/5/6/8；§5.5（Unified/Split Diff + 双态 porcelain + untracked 合成 + Session Write 拼接 + 行级批注）→ Task 1/4；§5.6（`SwiftTerm` PTY + `Pi bash` + 独立 `TerminalSessionManager`）→ Task 6/9；§5.7（`UNUserNotificationCenter` + 侧栏优先级状态点 + 微统计）→ Task 1/5；§5.8（视觉降噪令牌 + Context %）→ Task 2；§7（验收标准）→ Task 10。无遗漏。
- **Type consistency**：`SharedDocumentStore`、`TerminalSessionManager`、`InspectorWorkspace`、`InspectorTab`、`DiffSource`、`DiffReviewComment`、`DiffCommentFormatter`、`SessionWriteDiffBuilder`、`SessionAttention`、`NotificationPolicy`、`SystemNotificationService`、`MarkdownFileLinkPreprocessor` 在产生与消费任务间名称签名完全一致。
- **Proportion**：聚焦接口契约、测试断言、边界条件与校验命令，未将实现代码全文粘贴进计划。
