# Pie（PiCode）面向 `pi-rs` 的 macOS 工作台重构 — 阶段 1 实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将现有 `Pie`（PiCode）macOS 客户端收口为单一内置 `pi-rs` 运行时（保留可扩展 Harness 接口）、对齐 `pi-rs` 的 `flock()` 锁 / `PI_AGENT_DIR` / v4 JSONL 会话 / RPC 契约、合并单运行时设置与建项目流，并将 Composer 升级为基于 `STTextView` 的 TextKit 2 重度富交互输入框。

**Architecture:** 严格分层演进：`PiCode/Harness/` 保留 `AgentRuntime` / `HarnessDescriptor` / 可扩展 `HarnessID` / 工厂注册表与会话扫描扩展点，同时清理 6 个非 Pi 适配器与服务；`PiCode/Services/` 保持零第三方依赖，新增纯 Swift v4 JSONL 解码器与 `flock()` 信任锁以兼容 `Tools/SmokeTest/` 独立 `swiftc` 回归；仅 `PiCode/Features/Composer/` 引入 `krzyzanowskim/STTextView` SPM 依赖，封装 TextKit 2 渲染属性高亮插件、光标锚定无焦点 `NSPanel` 补全浮窗、IME 防误发与智能粘贴折叠。

**Tech Stack:** Swift 6.0、SwiftUI + AppKit（TextKit 2）、macOS 27.0 SDK（Xcode 27.3）、SQLite3、`krzyzanowskim/STTextView`（SPM）、`Localizable.xcstrings`（`en` + `zh-Hans`）、`pi-rs` CLI（`--mode rpc`）。

**Spec:** [docs/superpowers/specs/2026-12-19-pie-pirs-stage1-design.md](../specs/2026-12-19-pie-pirs-stage1-design.md)

## Global Constraints

- 平台与语言基线：`MACOSX_DEPLOYMENT_TARGET = 27.0`、`SWIFT_VERSION = 6.0`（Xcode 27.3 / Swift 6.4.4），`xcodebuild` 编译零 error。
- 工程完整性：严禁改动 `PiCode.xcodeproj/project.pbxproj` 中已有的 `DEVELOPMENT_TEAM = 86R6A58X39`，保持 `PBXFileSystemSynchronizedRootGroup` 结构。
- 依赖隔离：SPM 依赖 `krzyzanowskim/STTextView` 仅允许在 `PiCode/Features/Composer/` 内导入；`PiCode/Models/`、`PiCode/Services/`、`PiCode/Shared/` 必须保持零第三方依赖。
- 现存分支兼容：保留当前分支已有的 Xcode Preview 辅助代码（`PiCode/App/PreviewSupport.swift` 及相关 `#if DEBUG` 挂钩），清理非 Pi Harness 时同步收敛预览数据为 `.pi`。
- 运行时与协议边界：不跨仓库修改 `pi-rs`；不做旧版 v3 会话的本地只读回放、原地修改或自动/一键迁移；不向 `pi-rs` 传递 `--append-system-prompt` 或 `--no-context-files`。
- 多语言同步：所有新增或改动的面向用户文案必须同时维护 `PiCode/Localizable.xcstrings` 的 `en` 与 `zh-Hans` 条目，且保持应用内即时语言切换可用（通过 `Tools/SmokeTest/run-localization.sh` 校验）。
- 提示词保真：发送前不改写用户输入的 `@path` 与 `/command` 文本；Token 高亮必须使用 TextKit 2 临时渲染属性（`NSTextLayoutManager.addRenderingAttribute`），绝不修改底层文本存储属性。

## Review Focus

1. **旧版 `trust.json.lock/` 残留目录升级兼容**：旧版 `Pie` 在 `<agentDir>/trust.json.lock` 创建过目录锁；升级后 `ProjectTrustService.setDecision` 首次获取 `flock()` 时遇到空目录锁，必须安全清理残留空目录、创建常规锁文件并成功写入，绝不卡死或报 `EISDIR`（Task 2 测试覆盖）。
2. **历史持久化偏好 / SQLite 缓存含已移除 Harness ID**：旧 `UserDefaults` 或 `sessions.db` 中存有 `"claude-code"`、`"oh-my-pi"` 等已移除 ID 时，启动和读取必须静默回退到 `.pi` 而不崩溃或丢失项目（Task 1 与 Task 3 测试覆盖）。
3. **补全浮窗打开且中文 IME 处于组合态（`hasMarkedText() == true`）**：用户输入 `@zh` 后按 `Enter` 确认拼音候选词时，IME 必须优先于「接受补全」和「发送消息」，不得误选文件或误发送（Task 5 与 Task 7 测试覆盖）。
4. **高亮 `@file` / `/command` 后的撤销（`⌘Z`）与纯文本复制**：在 `STTextView` 中输入并渲染高亮 `@README.md` 后执行撤销，不得卡在属性变更上；复制到剪贴板必须是干净纯文本（Task 6 与 Task 7 测试覆盖）。
5. **多行正文中间位置 `@` 触发与 `⌥⇧⌘V` 绕过长文本折叠**：第 1 行已有 `@old.swift`、光标停在第 2 行中间输入 `@new` 时，补全触发和替换区间必须精确作用于光标前 token 而不破坏后续文本；通过 `⌥⇧⌘V` 粘贴 25 行文本必须绕过 `> 20` 行折叠阈值直接入框（Task 6 与 Task 7 测试覆盖）。

---

## File Structure

| 区域 | 变更类型 | 文件路径 | 职责 |
| :--- | :--- | :--- | :--- |
| Harness 抽象与清理 | Modify | `PiCode/Harness/HarnessID.swift` | 改为可扩展 `struct HarnessID: RawRepresentable, Codable, Hashable, Identifiable, Sendable`（内置 `.pi`） |
| Harness 抽象与清理 | Modify | `PiCode/Harness/HarnessCapabilities.swift` | 新增 `.cliSystemPromptAppend`（默认不含于 `.piFamily`） |
| Harness 抽象与清理 | Modify | `PiCode/Harness/HarnessDescriptor.swift` | 默认目录仅含 `.pi`（面向 `@pi-rs/cli`），支持动态描述符查询 |
| Harness 抽象与清理 | Modify | `PiCode/Harness/AgentRuntime.swift` | 工厂表注册机制（默认注册 `.pi` → `PiRPCClient`），移除 5 个非 Pi 分支 |
| Harness 抽象与清理 | Delete | `PiCode/Harness/Adapters/{ClaudeCode,Codex,DeepSeek,Muse,OpenCode}Runtime.swift`、`AgentRuntimeSupport.swift` | 删除非 Pi 具体适配器及无引用辅助文件 |
| Harness 抽象与清理 | Delete | `PiCode/Services/{OMP,DSH,Codex}ProviderService.swift`、`DeepSeekSessionHistory.swift` | 删除非 Pi 专属 Provider 与会话历史服务 |
| Harness 抽象与清理 | Modify | `PiCode/Services/HarnessSessionIndex.swift`、`HarnessProviderCatalog.swift`、`ProviderRegistry.swift`、`Harness/LocalHarnessAccountService.swift`、`Harness/HarnessLaunch.swift`、`Services/PiRPCClient.swift`、`Services/SessionTitleService.swift` | 收口为协议化会话扩展点与 `.pi` 主链路，移除 `ohMyPi` 协议协商与 `--no-context-files`、`--append-system-prompt` |
| `pi-rs` 路径/锁/发现 | Modify | `PiCode/Services/SessionIndex.swift`、`PiCode/Services/ProjectTrustService.swift`、`PiCode/Harness/HarnessInstallation.swift`、`PiCode/Services/PiDiscoveryService.swift`、`PiCode/Harness/HarnessDiscoveryService.swift`、`PiCode/Harness/HarnessUpdateChecker.swift`、`PiCode/Features/Session/PiSessionController.swift` | `PI_AGENT_DIR` 对齐、`flock()` 锁、本地软链/源码安装识别、`@pi-rs/cli` 更新通道与独立二进制 JS 扩展报错诊断 |
| `pi-rs` v4 会话 | Create | `PiCode/Services/PiSessionJSONLDecoder.swift` | 零依赖 v4 JSONL Header/Entry/Fact 解析与 `.legacyV3` 识别 |
| `pi-rs` v4 会话 | Modify | `PiCode/Models/Project.swift`、`PiCode/Services/SessionIndex.swift`、`PiCode/Services/PiSessionHistoryReader.swift`、`PiCode/Services/SessionCatalogDatabase.swift`、`PiCode/App/AppState.swift`、`PiCode/Features/Session/PiSessionController.swift`、`PiCode/Features/Sidebar/SidebarView.swift` | 持久化 `SessionFormatVersion`、v4 快开投影、点击 `.legacyV3` 拦截提示与「新建 v4 会话」引导 |
| 单运行时 UI 收口 | Modify | `PiCode/Features/Settings/SettingsView.swift`、`HarnessesSettingsView.swift`、`PiCode/Features/Sidebar/SidebarHeader.swift`、`PiCode/Features/Composer/ComposerModelPicker.swift`、`PiCode/Features/Palette/Sheets.swift`、`PiCode/Features/Root/RootView.swift`、`PiCode/App/AppState.swift`、`PiCode/App/PaletteCommand.swift`、`PiCode/App/PreviewSupport.swift`、`PiCode/Localizable.xcstrings` | 合并 `Harnesses` + `Diagnostics` 为 `Pi` Tab，隐藏单运行时切换器，跳过 `NewProjectSheet`，`ProjectSettingsSheet` 引导 `.pi/APPEND_SYSTEM.md` |
| `STTextView` Composer | Modify | `PiCode.xcodeproj/project.pbxproj` | 添加 `krzyzanowskim/STTextView` SPM 依赖（保留 `DEVELOPMENT_TEAM`） |
| `STTextView` Composer | Create | `PiCode/Features/Composer/ComposerTokenHighlightPlugin.swift`、`PiCode/Features/Composer/ComposerTriggerScanner.swift`、`PiCode/Features/Composer/ComposerCompletionPanelController.swift`、`PiCode/Features/Composer/ComposerPasteHandler.swift` | TextKit 2 渲染高亮插件、光标触发扫描器、无焦点 `NSPanel` 补全浮窗、智能粘贴与折叠芯片逻辑 |
| `STTextView` Composer | Modify | `PiCode/Features/Composer/ComposerTextView.swift`、`PiCode/Features/Composer/ComposerView.swift`、`PiCode/Models/Project.swift` | `STTextView` 封装、IME 防误发、光标矩形桥接、粘贴芯片预览与展开、双语文案 |
| 自动化验证 | Create / Modify | `Tools/SmokeTest/PiPathsTest.swift`、`TrustLockTest.swift`、`SessionV4Test.swift`、`MockOpenAIServer.swift`、`RPCSmokeTest.swift`、`ComposerKeyTest.swift`、`run-composer.sh`、`run.sh` | 覆盖锁/路径/v4 解析/回环 Mock `pi-rs` RPC 全链路与 `STTextView` Composer 回归 |

---

### Task 1: 保留可扩展 Harness 接口并清理非 Pi 具体实现

**Files:**
- Modify: `PiCode/Harness/HarnessID.swift`
- Modify: `PiCode/Harness/HarnessCapabilities.swift`
- Modify: `PiCode/Harness/HarnessDescriptor.swift`
- Modify: `PiCode/Harness/AgentRuntime.swift`
- Modify: `PiCode/Harness/HarnessLaunch.swift`
- Modify: `PiCode/Harness/HarnessRegistry.swift`
- Modify: `PiCode/Harness/LocalHarnessAccountService.swift`
- Modify: `PiCode/Services/HarnessSessionIndex.swift`
- Modify: `PiCode/Services/HarnessProviderCatalog.swift`
- Modify: `PiCode/Services/ProviderRegistry.swift`
- Modify: `PiCode/Services/PiRPCClient.swift`
- Modify: `PiCode/Services/SessionTitleService.swift`
- Modify: `PiCode/Services/PreferencesStore.swift`
- Modify: `PiCode/Models/Project.swift`
- Modify: `PiCode/Features/Session/PiSessionController.swift`
- Modify: `PiCode/App/AppState.swift`
- Modify: `PiCode/App/PreviewSupport.swift`
- Modify: `PiCode/Features/Settings/HarnessAPISettingsView.swift`
- Delete: `PiCode/Harness/Adapters/ClaudeCodeRuntime.swift`
- Delete: `PiCode/Harness/Adapters/CodexRuntime.swift`
- Delete: `PiCode/Harness/Adapters/DeepSeekRuntime.swift`
- Delete: `PiCode/Harness/Adapters/MuseRuntime.swift`
- Delete: `PiCode/Harness/Adapters/OpenCodeRuntime.swift`
- Delete: `PiCode/Harness/Adapters/AgentRuntimeSupport.swift`
- Delete: `PiCode/Services/OMPProviderService.swift`
- Delete: `PiCode/Services/DSHProviderService.swift`
- Delete: `PiCode/Services/CodexProviderService.swift`
- Delete: `PiCode/Services/DeepSeekSessionHistory.swift`
- Test: `Tools/SmokeTest/HarnessInterfaceTest.swift` + `Tools/SmokeTest/run-harness.sh`

**Interfaces:**
- Produces:
  - `struct HarnessID: RawRepresentable, Codable, Hashable, Identifiable, Sendable`（`static let pi = HarnessID(rawValue: "pi")`，`init(rawValue: String)`，单值字符串 `Codable`）
  - `HarnessCapabilities.cliSystemPromptAppend`（`rawValue: 1 << 24`，不包含在 `.piFamily` 中）
  - `AgentRuntimeFactory.register(_ id: HarnessID, builder: @escaping @Sendable (AgentRuntimeLaunchContext) -> any AgentRuntime)` 与 `AgentRuntimeFactory.make(...) -> any AgentRuntime`
  - `protocol HarnessSessionProvider: Sendable { var harnessID: HarnessID { get }; func loadSessions() -> [SessionRef] }` 与 `HarnessSessionIndex.register(_ provider: any HarnessSessionProvider)`
  - `PreferencesStore.resolvedHarnessID(_ stored: HarnessID?, available: [HarnessID]) -> HarnessID`（未知/已移除 ID 自动回退 `.pi`）

- [ ] **Step 1: 编写 Harness 可扩展接口与旧偏好回退的失败测试**

Create `Tools/SmokeTest/HarnessInterfaceTest.swift` and `Tools/SmokeTest/run-harness.sh` asserting:
```swift
// 1. HarnessID 支持自定义 rawValue 并以单值字符串 Codable 往返
let custom = HarnessID(rawValue: "custom-agent")
let encoded = try JSONEncoder().encode(custom)
check("HarnessID encodes as bare JSON string", String(decoding: encoded, as: UTF8.self) == "\"custom-agent\"")
check("HarnessID decodes back", try JSONDecoder().decode(HarnessID.self, from: encoded) == custom)

// 2. 内置 HarnessDescriptor.all 仅包含 .pi，且 .pi 不包含 .cliSystemPromptAppend
check("only pi is built-in", HarnessDescriptor.all.map(\.id) == [.pi])
check("pi-rs disables cliSystemPromptAppend", !HarnessDescriptor.descriptor(for: .pi).capabilities.contains(.cliSystemPromptAppend))

// 3. HarnessLaunch 对 .pi 不输出 --append-system-prompt；对启用了 .cliSystemPromptAppend 的自定义 descriptor 输出它
let piArgs = HarnessLaunch.piFamilyArguments(for: .descriptor(for: .pi), sessionFile: nil, systemPrompt: "hello", model: nil, trustArguments: ["--approve"], extra: [])
check("pi omits --append-system-prompt", !piArgs.contains("--append-system-prompt"))
var customDesc = HarnessDescriptor.descriptor(for: .pi)
customDesc.capabilities.insert(.cliSystemPromptAppend)
let customArgs = HarnessLaunch.piFamilyArguments(for: customDesc, sessionFile: nil, systemPrompt: "hello", model: nil, trustArguments: [], extra: [])
check("capable harness includes --append-system-prompt", customArgs.contains("--append-system-prompt"))

// 4. 历史偏好中已移除的 harnessID（如 "claude-code"、"oh-my-pi"）平滑回退到 .pi
check("removed harness falls back to pi", PreferencesStore.resolvedHarnessID(HarnessID(rawValue: "claude-code"), available: [.pi]) == .pi)

// 5. SessionTitleService 不包含 --no-context-files
check("title args omit --no-context-files", !SessionTitleService.arguments(for: .descriptor(for: .pi), model: nil, prompt: "hi").contains("--no-context-files"))
```

- [ ] **Step 2: 运行测试确认失败**

Run: `./Tools/SmokeTest/run-harness.sh`
Expected: FAIL（`HarnessID` 仍为 enum、`cliSystemPromptAppend` 不存在、`HarnessDescriptor.all.count == 7`、`SessionTitleService.arguments` 不存在或含 `--no-context-files`）

- [ ] **Step 3: 重构 Harness 抽象接口并移除 6 个非 Pi 具体适配器**

1. `PiCode/Harness/HarnessID.swift`：改为 `struct HarnessID: RawRepresentable, Codable, Hashable, Identifiable, Sendable`，内置 `static let pi = HarnessID(rawValue: "pi")`；保留 `displayName` / `commandName` / `hasAdapter`（对 `.pi` 返回 `"Pi"` / `"pi"` / `true`，其余走注册描述符或 `rawValue`）。
2. `PiCode/Harness/HarnessCapabilities.swift`：新增 `static let cliSystemPromptAppend = HarnessCapabilities(rawValue: 1 << 24)`；`.piFamily` 保持不含 `.cliSystemPromptAppend`。
3. `PiCode/Harness/HarnessDescriptor.swift`：`static let all` 仅保留 `.pi`；`descriptor(for:)` 对未知 ID 安全回退到 `.pi` 或查找已注册表。
4. `PiCode/Harness/AgentRuntime.swift`：引入 `AgentRuntimeLaunchContext` 与可注册 `AgentRuntimeFactory`（默认注册 `.pi` → `PiRPCClient`，`make(...)` 查注册表，未注册时回退抛出/返回明确错误）。
5. `PiCode/Harness/HarnessLaunch.swift`：移除非 Pi case，仅在 `descriptor.capabilities.contains(.cliSystemPromptAppend)` 时追加 `--append-system-prompt`。
6. `PiCode/Services/PiRPCClient.swift`：移除 `ohMyPi` 专属的 `negotiateProtocolIfNeeded` / `protocolNegotiationTask`。
7. `PiCode/Services/SessionTitleService.swift`：抽离 `static func arguments(for:model:prompt:) -> [String]` 供单测直接断言，并移除 `--no-context-files` 和 `.ohMyPi` 分支。
8. `PiCode/Services/HarnessSessionIndex.swift`：改为 `HarnessSessionProvider` 协议与可扩展注册列表（默认空或由 `SessionIndex` 承担 Pi 扫描，不再扫描 `~/.omp`、`~/.claude`、`~/.codex`、`~/.dsh`）。
9. 删除 6 个非 Pi 适配器与 4 个专属服务文件，同步清理 `HarnessProviderCatalog.swift`、`ProviderRegistry.swift`、`LocalHarnessAccountService.swift`、`HarnessAPISettingsView.swift`、`PreferencesStore.swift`（新增 `resolvedHarnessID(_:available:)` 并在初始化/读取 `defaultHarnessID` 与 `ProjectSettings` 时兜底回退 `.pi`）、`Models/Project.swift`（`SessionRef.resumeIdentifier`）、`AppState.swift`、`PiSessionController.swift`、`PreviewSupport.swift`（预览安装列表收敛为 `.pi`）。

- [ ] **Step 4: 验证单测、既有冒烟与工程编译通过**

Run:
- `./Tools/SmokeTest/run-harness.sh`
- `./Tools/SmokeTest/run-json.sh`
- `./Tools/SmokeTest/run-title.sh`
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`

Expected: 全部 PASS，零编译 error。

- [ ] **Step 5: 提交 Task 1**

```bash
git add PiCode Tools/SmokeTest/HarnessInterfaceTest.swift Tools/SmokeTest/run-harness.sh
git commit -m "refactor: retain pluggable harness interfaces and streamline built-in runtime to pi"
```

---

### Task 2: `pi-rs` 专属路径、`flock()` 信任锁、二进制发现与更新通道

**Files:**
- Modify: `PiCode/Services/SessionIndex.swift` (`PiPaths`)
- Modify: `PiCode/Services/ProjectTrustService.swift`
- Modify: `PiCode/Harness/HarnessInstallation.swift`
- Modify: `PiCode/Harness/HarnessDescriptor.swift`
- Modify: `PiCode/Services/PiDiscoveryService.swift`
- Modify: `PiCode/Harness/HarnessDiscoveryService.swift`
- Modify: `PiCode/Harness/HarnessUpdateChecker.swift`
- Modify: `PiCode/Features/Root/SetupViews.swift`
- Modify: `PiCode/Features/Session/PiSessionController.swift`
- Modify: `Tools/SmokeTest/PiPathsTest.swift`
- Create: `Tools/SmokeTest/TrustLockTest.swift`
- Create: `Tools/SmokeTest/run-trust-lock.sh`

**Interfaces:**
- Consumes: `HarnessDescriptor(.pi)`、`HarnessID.pi`（Task 1）
- Produces:
  - `PiPaths.agentDirectory`（优先 `PI_AGENT_DIR`，回退 `~/.pi/agent`）与 `PiPaths.sessionsDirectory`（优先 `settings.json` 的 `sessionDir`，回退 `<agentDirectory>/sessions`）
  - `HarnessInstallation.InstallSource`（`.npm` | `.bun` | `.localBinary`）、`HarnessInstallation.resolvedExecutableURL: URL`、`HarnessInstallation.supportsInAppUpdate: Bool`
  - `ProjectTrustService` 基于 POSIX `flock()` 的常规文件锁（`<agentDirectory>/trust.json.lock`）
  - `PiSessionController.diagnosticHint(forStderr stderr: String) -> String?`（识别独立 Rust 二进制遇 JS 扩展报错）

- [ ] **Step 1: 编写 `PiPaths`、`flock()` 锁（含残留目录恢复）与二进制来源分类的失败测试**

1. 更新 `Tools/SmokeTest/PiPathsTest.swift`：验证 `PI_AGENT_DIR` 覆盖生效、`settings.json` `sessionDir` 生效、且与真实 `pi --mode rpc` 写入路径完全一致。
2. 新建 `Tools/SmokeTest/TrustLockTest.swift` 与 `Tools/SmokeTest/run-trust-lock.sh`：
```swift
// 1. 常规写入创建常规文件 trust.json.lock（非目录）且写完后文件保留
try service.setDecision(cwd: projectDir.path, decision: true)
var isDir: ObjCBool = false
check("lock path exists as regular file", FileManager.default.fileExists(atPath: lockPath, isDirectory: &isDir) && !isDir.boolValue)

// 2. 模拟旧版 Pie 遗留的空目录 trust.json.lock/：setDecision 自动清理空目录并成功加 flock 写入
try FileManager.default.removeItem(atPath: lockPath)
try FileManager.default.createDirectory(atPath: lockPath, withIntermediateDirectories: false)
try service.setDecision(cwd: projectDir.path, decision: false)
check("recovered from legacy lock directory", service.savedDecision(cwd: projectDir.path)?.decision == false)

// 3. 并发 flock 互斥：父进程持有 LOCK_EX 时子进程/并发任务阻塞等待，释放后写入不丢数据
// 4. HarnessInstallation 来源分类：~/.local/bin/pi -> ~/.local/bin/pi-rs 与 ~/.cargo/bin/pi 判为 .localBinary（supportsInAppUpdate == false）；npm/bun 全局路径判为 .npm / .bun
// 5. diagnosticHint(forStderr:) 识别 "native-only Rust adapter" stderr 并返回明确诊断提示
```

- [ ] **Step 2: 运行测试确认失败**

Run: `./Tools/SmokeTest/run-paths.sh && ./Tools/SmokeTest/run-trust-lock.sh`
Expected: FAIL（`PiPaths` 未读取 `PI_AGENT_DIR`；`ProjectTrustService` 仍使用 `mkdir` 目录锁并删除锁；`InstallSource` 不存在）

- [ ] **Step 3: 实现 `PiPaths`、`flock()` 信任锁、`@pi-rs/cli` 渠道与诊断提示**

1. `PiCode/Services/SessionIndex.swift`（`PiPaths`）：`agentDirectory` 读取 `PI_AGENT_DIR`（支持 `~` 与 `file://`），否则 `~/.pi/agent`；`sessionsDirectory` 读取 `<agentDirectory>/settings.json` 的绝对路径 `sessionDir`，否则 `<agentDirectory>/sessions`。
2. `PiCode/Services/ProjectTrustService.swift`：重写 `withTrustLock` 使用 `Darwin.open(lockPath, O_CREAT | O_RDWR, 0o600)` + `flock(fd, LOCK_EX)`，结束时 `flock(fd, LOCK_UN)` + `close(fd)`，**不删除锁文件**；在 `open` 前若检测到 `lockPath` 为旧版残留空目录则 `rmdir` 清理后再创建常规锁文件（若为非空目录则抛清晰错误，避免误删用户文件）。
3. `PiCode/Harness/HarnessInstallation.swift`：新增 `enum InstallSource: String, Equatable, Sendable { case npm, bun, localBinary }`、`var resolvedExecutableURL: URL`、`var supportsInAppUpdate: Bool { installSource != .localBinary }` 与静态分类辅助方法 `classifyInstallSource(executableURL:resolvedURL:)`。
4. `PiCode/Services/PiDiscoveryService.swift` & `PiCode/Harness/HarnessDiscoveryService.swift`：fallback 列表补充 `~/.local/bin/pi`、`~/.local/bin/pi-rs`、`~/.cargo/bin/pi`；构造 `HarnessInstallation` 时填充 `resolvedExecutableURL = url.resolvingSymlinksInPath()` 与 `installSource`。
5. `PiCode/Harness/HarnessDescriptor.swift` & `PiCode/Features/Root/SetupViews.swift` & `PiCode/Harness/HarnessUpdateChecker.swift`：将安装命令与 npm dist-tags 检测目标切换为 `@pi-rs/cli`（`npm install --global @pi-rs/cli`、`bun install -g @pi-rs/cli`）；当 `installation.supportsInAppUpdate == false` 时跳过 npm 远程检查或标注本地安装。
6. `PiCode/Features/Session/PiSessionController.swift`：新增 `static func diagnosticHint(forStderr: String) -> String?`，匹配 `pi-rs` 的 `"native-only Rust adapter"` 报错并生成清晰中英诊断信息展示在连接错误横幅中（不自动追加 `--no-extensions`）。

- [ ] **Step 4: 验证路径、锁与编译全部通过**

Run:
- `./Tools/SmokeTest/run-paths.sh`
- `./Tools/SmokeTest/run-trust-lock.sh`
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`

Expected: 全部 PASS。

- [ ] **Step 5: 提交 Task 2**

```bash
git add PiCode Tools/SmokeTest/PiPathsTest.swift Tools/SmokeTest/TrustLockTest.swift Tools/SmokeTest/run-trust-lock.sh
git commit -m "feat: align PiPaths, flock trust lock, discovery, and diagnostics with pi-rs"
```

---

### Task 3: `pi-rs` v4 JSONL 会话索引、首屏快开与 `.legacyV3` 拦截策略

**Files:**
- Create: `PiCode/Services/PiSessionJSONLDecoder.swift`
- Modify: `PiCode/Models/Project.swift` (`SessionFormatVersion`、`SessionRef.formatVersion`)
- Modify: `PiCode/Services/SessionIndex.swift`
- Modify: `PiCode/Services/PiSessionHistoryReader.swift`
- Modify: `PiCode/Services/SessionCatalogDatabase.swift`
- Modify: `PiCode/App/AppState.swift`
- Modify: `PiCode/Features/Session/PiSessionController.swift`
- Modify: `PiCode/Features/Sidebar/SidebarView.swift`
- Modify: `PiCode/Features/Root/RootView.swift`
- Modify: `PiCode/Features/Root/NewProjectSheet.swift`
- Create: `Tools/SmokeTest/SessionV4Test.swift`
- Create: `Tools/SmokeTest/run-session-v4.sh`

**Interfaces:**
- Consumes: `PiPaths`（Task 2）、`HarnessID.pi`（Task 1）
- Produces:
  - `enum SessionFormatVersion: String, Codable, Equatable, Sendable { case v4, legacyV3, unknown }`
  - `SessionRef.formatVersion: SessionFormatVersion`
  - `enum PiSessionJSONLDecoder`:
    - `static func parseMetadata(fileURL: URL, headBytes: Int, tailBytes: Int) -> SessionRef?`
    - `static func decodeEntries(from data: Data) -> (format: SessionFormatVersion, entries: [JSONValue])`
  - `AppState.legacyV3Notice: LegacyV3Notice?`（`session: SessionRef`，提供「新建 v4 会话」与「关闭」操作，打开 `.legacyV3` 时触发拦截）

- [ ] **Step 1: 编写 v4 JSONL 解析、历史投影、SQLite 缓存与 `.legacyV3` 识别的失败测试**

Create `Tools/SmokeTest/SessionV4Test.swift` and `Tools/SmokeTest/run-session-v4.sh` testing:
1. 真实 `pi-rs` v4 JSONL 样例（`kind: "header", version: 4, id, createdAt: <epoch_ms>, parentSessionId, cwd` + 多条 `kind: "entry"` 用户/助手消息 + 多条 `kind: "fact"` 重命名记录）：
   - `SessionIndex.parse(fileURL:)` 正确提取 `formatVersion == .v4`、`sessionId`、`cwd`、`createdAt`、`parentSession`、`messageCount`、`firstUserMessage` 和最后一条生效的 `name`。
   - `PiSessionJSONLDecoder.decodeEntries(from:)` 将 v4 `entry` 投影为 `PiSessionEntry` 可消费的消息记录（含 `role`、`content`、`timestamp`）。
2. 旧版 v3 JSONL 样例（`type: "session", id, cwd, timestamp` + `type: "message"`）：
   - `SessionIndex.parse(fileURL:)` 正确识别并标记 `formatVersion == .legacyV3`，不丢标题与 `cwd`。
3. `SessionCatalogDatabase` 往返读写：
   - 写入包含 `.v4` 和 `.legacyV3` 的 `ProjectGroup` 后重新加载，`formatVersion` 完整保留；旧版 schema 表（无 `format_version` 列）打开时自动重建而不崩溃；库中残留旧 `harness_id = "claude-code"` 回退为 `.pi`。

- [ ] **Step 2: 运行测试确认失败**

Run: `./Tools/SmokeTest/run-session-v4.sh`
Expected: FAIL（`SessionFormatVersion` 与 `PiSessionJSONLDecoder` 尚未定义）

- [ ] **Step 3: 实现 `PiSessionJSONLDecoder`、缓存升级与 `.legacyV3` 预检拦截**

1. `PiCode/Models/Project.swift`：定义 `SessionFormatVersion`，在 `SessionRef` 上增加 `var formatVersion: SessionFormatVersion = .unknown`。
2. `PiCode/Services/PiSessionJSONLDecoder.swift`：核对 `/Users/bytedance/Documents/pi-rs-community/pi-rs/crates/pi-session-core/src/types.rs` 中 `SessionHeader`、`SessionMutation::Entry`、`SessionFact::Name` 的实际 JSON 线格式，实现零依赖的流式元数据解析与 `PiSessionEntry` 兼容投影。
3. `PiCode/Services/SessionIndex.swift` & `PiCode/Services/PiSessionHistoryReader.swift`：委托给 `PiSessionJSONLDecoder`；读取 v4 文件时过滤 header/lane/fact 并返回投影后的 entry 数组。
4. `PiCode/Services/SessionCatalogDatabase.swift`：在 `sessions` 表增加 `format_version TEXT NOT NULL DEFAULT 'unknown'` 列，通过 `PRAGMA user_version` 检测旧库并重建表；加载时将不在已注册集合中的 `harness_id` 回退为 `.pi`。
5. `PiCode/App/AppState.swift`、`PiSessionController.swift`、`SidebarView.swift`、`RootView.swift`：
   - `AppState.open(session:)` 与 `PiSessionController.switchSession(to:)` 在启动/切换前检查 `session.formatVersion == .legacyV3`（若 `formatVersion == .unknown` 且存在 `filePath`，同步探测首行）；命中 `.legacyV3` 时直接拦截返回，保持当前会话不变、不启动 `pi-rs`、不写原文件，并设置 `state.legacyV3Notice` 弹出清晰中英提示（说明旧版 v3 不支持继续对话 + 提供「新建 v4 会话」按钮调用 `startNewSession(projectPath:)`）。
   - `SidebarView` 对 `.legacyV3` 会话行显示轻量 `v3` 标签提示。

- [ ] **Step 4: 验证 v4 单测、索引测试与工程编译**

Run:
- `./Tools/SmokeTest/run-session-v4.sh`
- `./Tools/SmokeTest/run-index.sh`
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`

Expected: 全部 PASS。

- [ ] **Step 5: 提交 Task 3**

```bash
git add PiCode Tools/SmokeTest/SessionV4Test.swift Tools/SmokeTest/run-session-v4.sh
git commit -m "feat: add pi-rs v4 JSONL session decoding and legacy v3 guard"
```

---

### Task 4: 单运行时桌面 UI 收口（合并 `Pi` 设置页、精简侧边栏/选择器与建项目流）

**Files:**
- Modify: `PiCode/Features/Settings/SettingsView.swift`
- Modify: `PiCode/Features/Settings/HarnessesSettingsView.swift`
- Modify: `PiCode/Features/Sidebar/SidebarHeader.swift`
- Modify: `PiCode/Features/Composer/ComposerModelPicker.swift`
- Modify: `PiCode/Features/Palette/Sheets.swift` (`ProjectSettingsSheet`)
- Modify: `PiCode/Features/Root/RootView.swift`
- Modify: `PiCode/Features/Root/NewProjectSheet.swift`
- Modify: `PiCode/App/AppState.swift`
- Modify: `PiCode/App/PaletteCommand.swift`
- Modify: `PiCode/App/PreviewSupport.swift`
- Modify: `PiCode/Localizable.xcstrings`

**Interfaces:**
- Consumes: `HarnessCapabilities.cliSystemPromptAppend`（Task 1）、`HarnessInstallation.resolvedExecutableURL` & `supportsInAppUpdate`（Task 2）、`AppState.legacyV3Notice`（Task 3）
- Produces:
  - 收敛后的 5-case `SettingsTab`（`.general`、`.composer`、`.pi`、`.providers`、`.sessions`，`PaletteCommand` 全部路由至 `.pi`）
  - 单运行时自适应显示规则（`state.harnesses.usableHarnesses.count <= 1` 时自动隐藏多 Harness 切换 UI，保留多运行时扩展分支）
  - 跳过 `NewProjectSheet` 的直接打开项目文件夹流程

- [ ] **Step 1: 合并 `SettingsTab` 中的 `Harnesses` 与 `Diagnostics` 为统一 `Pi` Tab**

1. `PiCode/Features/Settings/SettingsView.swift`：
   - 移除 `SettingsTab.harnesses`（或将原 `.harnesses` 与 `.pi` 合并为 `.pi`，标题 `L10n.string("Pi")`，图标 `"package"`，归属 `.integrations` 或 `.coding` 保持菜单分组均衡）。
   - 重写 `PiSettingsTab`，在一个页面内按清晰分段整合：
     - **Pi 运行时状态**：版本号、可执行路径与软链解析目标（`resolvedExecutableURL`）、安装来源徽章（本地安装自动禁用应用内 npm Update 并隐藏误导按钮，npm/bun 安装支持检查与更新）、安装/重试探测按钮；若未来 `descriptors.count > 1` 则自然展开多运行时列表。
     - **API 凭证（`auth.json`）**：复用原 `HarnessAPISettingsView` 区块。
     - **启动参数与配置文件**：额外启动参数（`extraLaunchArguments`）、`settings.json` / `trust.json` / `auth.json` / `models.json` 快捷 Reveal 与打开目录按钮。
     - **诊断日志**：RPC 载荷记录查看与清空。
   - 同步清理 `HarnessesSettingsView.swift` 中不再使用的独立页面壳与 `AddHarnessSheet` 冗余入口（保留可复用的安装日志 Sheet 与辅助方法）。
   - 更新 `PaletteCommand.swift`、`AppState.swift`、`PreviewSupport.swift` 中对 `.harnesses` 的引用改为 `.pi`。

- [ ] **Step 2: 收口 `SidebarHeader`、`ComposerModelPicker`、`NewProjectSheet` 与 `ProjectSettingsSheet`**

1. `PiCode/Features/Sidebar/SidebarHeader.swift`：当 `state.harnesses.usableHarnesses.count <= 1` 时不渲染下拉切换菜单，显示简洁静态标题（点击或右键可按需跳设置，不展示带箭头的切换器）；多于 1 个运行时恢复原 `Menu`。
2. `PiCode/Features/Composer/ComposerModelPicker.swift`：`rootList` 中仅当 `state.harnesses.usableHarnesses.count > 1` 时显示 `Harness` 钻取行，单运行时下直接展示 `Provider`、`Model` 与 `ComposerReasoningSlider`。
3. `PiCode/App/AppState.swift`、`PiCode/Features/Root/RootView.swift` & `PiCode/Features/Root/NewProjectSheet.swift`：打开/添加项目文件夹时，当 `harnesses.usableHarnesses.count <= 1` 时直接将项目加入并调用 `startNewSession(projectPath:)`，不再弹 `NewProjectSheet`（仅在未来注册了多个运行时才设置 `pendingNewProjectPath`）；同步将 `NewProjectSheet` 中的 `"Settings → Harnesses"` 文案更新为 `"Settings → Pi"`。
4. `PiCode/Features/Palette/Sheets.swift`（`ProjectSettingsSheet`）：
   - 当 `usableHarnesses.count <= 1` 时隐藏 `Harness` 下拉框；
   - 检查所选 Harness 的 `capabilities.contains(.cliSystemPromptAppend)`：不支持时（`pi-rs`）隐藏自由编辑的 `TextEditor`，显示简洁说明提示在项目目录放置 `.pi/APPEND_SYSTEM.md`（若文件已存在提供「在 Finder 中显示」按钮）。

- [ ] **Step 3: 补全中英本地化条目并执行编译与本地化验证**

在 `PiCode/Localizable.xcstrings` 为 Task 1–4 全部新增和修改文案补齐 `en` 与 `zh-Hans` 翻译，然后运行：
- `./Tools/SmokeTest/run-localization.sh`
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`

Expected: 本地化校验零遗漏，Xcode 构建零 error（包含 `#if DEBUG` Previews 正常编译）。

- [ ] **Step 4: 提交 Task 4**

```bash
git add PiCode
git commit -m "feat: consolidate single-runtime Pi settings, pickers, and project flow"
```

---

### Task 5: 接入 `STTextView` SPM 依赖并完成核心 `ComposerTextView` 替换与 IME 防护

**Files:**
- Modify: `PiCode.xcodeproj/project.pbxproj`（添加 `XCRemoteSwiftPackageReference` 与 `XCSwiftPackageProductDependency`：`STTextView`；保留 `DEVELOPMENT_TEAM = 86R6A58X39`）
- Create: `PiCode/Features/Composer/ComposerKeyArbitrator.swift`（纯逻辑键位与 IME 仲裁状态机，可独立单测）
- Modify: `PiCode/Features/Composer/ComposerTextView.swift`
- Modify: `PiCode/Features/Composer/ComposerView.swift`（适配新回调签名）

**Interfaces:**
- Consumes: `PreferencesStore.SendKey`、`ComposerMetrics`、`AppTheme`
- Produces:
  - `enum ComposerKeyAction: Equatable, Sendable { case passThrough, insertNewline, send, followUp, acceptSuggestion, moveSuggestion(Int), dismissSuggestions, escape }`
  - `enum ComposerKeyArbitrator`:
    - `static func resolve(key: ComposerKeyEvent, hasMarkedText: Bool, suggestionsActive: Bool, sendKey: PreferencesStore.SendKey) -> ComposerKeyAction`
  - `ComposerTextView`（基于 AppKit `STTextView` + `NSScrollView`）：新增 `var onCaretContextChange: ((ComposerCaretContext) -> Void)?`、`var onPastePayload: ((ComposerPastePayload) -> Bool)?`、`var pendingReplacement: ComposerRangeReplacement?`、`var plugins: [any STPlugin]`

- [ ] **Step 1: 在 `PiCode.xcodeproj` 中添加 `krzyzanowskim/STTextView` SPM 依赖并验证解析编译**

1. 向 `PiCode.xcodeproj/project.pbxproj` 添加远程 Swift Package `https://github.com/krzyzanowskim/STTextView`（使用最新稳定 2.x/3.x tag 并在本机 Xcode 27.3 下解析生成 `Package.resolved`），仅绑定到 `PiCode` app target；核对 `DEVELOPMENT_TEAM = 86R6A58X39` 未被改动。
2. Run: `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -resolvePackageDependencies && xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`
Expected: SPM 解析成功且构建通过。

- [ ] **Step 2: 实现纯函数 `ComposerKeyArbitrator` 并覆盖全部键位与 IME 优先级**

在 `PiCode/Features/Composer/ComposerKeyArbitrator.swift` 实现严格优先级：
1. `hasMarkedText == true` → 无论 `suggestionsActive` 或修饰键如何，一律返回 `.passThrough`（放行给系统输入法）。
2. `suggestionsActive == true` → `Return`/`Tab` 返回 `.acceptSuggestion`，`Up`/`Down` 返回 `.moveSuggestion(-1 / +1)`，`Escape` 返回 `.dismissSuggestions`。
3. `Option + Return` → `.followUp`。
4. `Shift + Return` → `.insertNewline`。
5. `Return` / `Command + Return` → 按 `sendKey` 返回 `.send` 或 `.insertNewline`。
6. `Escape` → `.escape`。

- [ ] **Step 3: 用 `STTextView` 重写 `ComposerTextView.swift` 并保持 2–6 行自适应高度**

1. 继承/配置 AppKit `STTextView`（置于 `NSScrollView` 内）：
   - 保持现有字体（`Typography.baseSize`）、自适应明暗颜色、占位符绘制（与正文基线对齐）、禁用自动引号/破折号/拼写替换、`isEditable = isEnabled`、`allowsUndo = true`、`focusTick` 聚焦以及外部程序化改写 `text`（如草稿加载、`composerPrefill`、`composerInsertion`）时的安全光标钳制。
   - 重写键盘入口（`keyDown(with:)` / `doCommand(by:)`）调用 `ComposerKeyArbitrator.resolve(...)`，在 `hasMarkedText()` 为真时优先交由 `interpretKeyEvents` / `super` 处理。
   - 在 `sizeThatFits` 中基于 `STTextView` 的 TextKit 2 `textLayoutManager` 排版高度计算目标高度并夹紧在 `[ComposerMetrics.editorMinHeight, ComposerMetrics.editorMaxHeight]`（2–6 行），避免编辑时闪烁或被撑满最大高度。
   - 每次选区或文本变化后汇报 `ComposerCaretContext(text: String, utf16Offset: Int, caretScreenRect: NSRect, window: NSWindow?)`，并支持按 `NSRange` 执行精确替换（保持撤销栈连贯、光标落在替换文本之后）。
2. 核对 `PiCode/Models/`、`PiCode/Services/`、`PiCode/Shared/` 无任何 `import STTextView`。

- [ ] **Step 4: 验证工程编译及非 Composer 冒烟脚本零回归**

Run:
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`
- `./Tools/SmokeTest/run-json.sh && ./Tools/SmokeTest/run-paths.sh && ./Tools/SmokeTest/run-session-v4.sh`

Expected: 全部 PASS。

- [ ] **Step 5: 提交 Task 5**

```bash
git add PiCode.xcodeproj PiCode/Features/Composer
git commit -m "feat: replace ComposerTextView with STTextView and IME-safe key arbitration"
```

---

### Task 6: 实现 `ComposerTokenHighlightPlugin`（TextKit 2）与光标锚定补全浮窗

**Files:**
- Create: `PiCode/Features/Composer/ComposerTokenHighlightPlugin.swift`
- Create: `PiCode/Features/Composer/ComposerTriggerScanner.swift`
- Create: `PiCode/Features/Composer/ComposerCompletionPanelController.swift`
- Modify: `PiCode/Features/Composer/ComposerView.swift`
- Modify: `PiCode/Features/Composer/ComposerTextView.swift`

**Interfaces:**
- Consumes: `ComposerTextView`（`ComposerCaretContext`、`ComposerRangeReplacement`、`plugins`）（Task 5）
- Produces:
  - `struct ComposerTokenMatch: Equatable, Sendable { enum Kind { case command, fileMention }; let kind: Kind; let utf16Range: NSRange }`
  - `enum ComposerTriggerScanner`:
    - `static func activeTrigger(in text: String, caretUTF16Offset: Int) -> ComposerActiveTrigger?`（含 `.command(query, replaceRange)` / `.file(query, replaceRange)`）
    - `static func highlightTokens(in text: String) -> [ComposerTokenMatch]`
  - `final class ComposerTokenHighlightPlugin: STPlugin`（仅通过 `textLayoutManager.addRenderingAttribute` 着色，绝不写入 `NSTextContentStorage`）
  - `@MainActor final class ComposerCompletionPanelController`（管理 `.nonactivatingPanel` 浮窗的定位、翻转、夹紧、内容更新与隐藏）

- [ ] **Step 1: 实现 `ComposerTriggerScanner`（光标前触发扫描 + 全文高亮 token 匹配）**

在 `PiCode/Features/Composer/ComposerTriggerScanner.swift` 实现纯 Swift 字符串算法：
- `activeTrigger(in:caretUTF16Offset:)`：
  - 若光标位于首行、文本以 `/` 开头且 `/` 到光标间无空白/换行 → 返回 `.command(query, replaceRange: 0..<caretUTF16Offset)`；
  - 否则从 `caretUTF16Offset` 向前扫描至最近的空白/换行/行首，若该 token 以 `@` 开头且其前一位是行首或空白 → 返回 `.file(query, replaceRange: atUTF16Offset..<caretUTF16Offset)`（确保第 1 行旧 `@old.swift` 不会干扰第 2 行中间的 `@new` 触发）。
- `highlightTokens(in:)`：匹配行首 `/command`（非空命令名）以及行首/空白后的 `@nonWhitespacePath`（排除单独 `@` 字符或邮箱格式 `a@b.com`）。

- [ ] **Step 2: 实现 `ComposerTokenHighlightPlugin: STPlugin`**

在 `PiCode/Features/Composer/ComposerTokenHighlightPlugin.swift` 实现：
- 在 `setUp(context:)` 中订阅文本变更与布局刷新，调用 `ComposerTriggerScanner.highlightTokens(in:)` 计算受影响段落的 token 范围；
- 通过 TextKit 2 `textLayoutManager.removeRenderingAttribute(...)` 清理旧范围，再使用 `textLayoutManager.addRenderingAttribute(.foregroundColor, value: ..., for: textRange)` 与 `.backgroundColor`（自适应 `AppTheme` 明暗语义色）施加临时渲染样式；
- 绝不调用 `textContentStorage.textStorage?.addAttribute(...)`，确保 `⌘Z` 撤销栈与复制纯文本零污染。

- [ ] **Step 3: 实现光标锚定无焦点浮窗 `ComposerCompletionPanelController` 并接入 `ComposerView`**

1. `PiCode/Features/Composer/ComposerCompletionPanelController.swift`：
   - 创建无边框圆角 `NSPanel`（`styleMask: [.borderless, .nonactivatingPanel]`，`isFloatingPanel = true`，`hidesOnDeactivate = true`，`backgroundColor = .clear`，`hasShadow = true`），内容托管 SwiftUI `ComposerSuggestionList`。
   - 定位逻辑 `position(relativeTo caretScreenRect: NSRect, in parentWindow: NSWindow, panelSize: CGSize) -> NSRect`（抽离为可单测纯函数）：默认置于光标上方 `6pt`；若超出所属窗口/屏幕顶部可见区则翻转至光标下方 `6pt`；水平方向夹紧在主窗口左右边界内。
   - 监听所属 `NSWindow` 的 `didResignKeyNotification` / `didMoveNotification` / `didResizeNotification` 自动隐藏或重定位，防止孤儿浮窗残留。
2. `PiCode/Features/Composer/ComposerView.swift`：
   - 移除输入框上方固定的 `ComposerSuggestionList` 内联渲染，改由 `ComposerCompletionPanelController` 驱动；
   - `accept(suggestion:)` 不再用 `text.lastIndex(of: "@")` 截断整段文本，而是通过 `ComposerRangeReplacement(range: activeTrigger.replaceRange, insertion: suggestion.insertion)` 精确替换触发区间，光标紧跟插入结果后。
   - `handleEscape()` 在浮窗可见时仅收起当前触发态（或标记本轮已关闭直到光标/文本再次变化），**不删除用户已输入的文本**。

- [ ] **Step 4: 验证构建通过**

Run: `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`
Expected: PASS，零编译 error。

- [ ] **Step 5: 提交 Task 6**

```bash
git add PiCode/Features/Composer
git commit -m "feat: add TextKit 2 token highlight plugin and caret-anchored completion panel"
```

---

### Task 7: 智能粘贴拦截、长文本折叠芯片与 Composer 自动化验证升级

**Files:**
- Create: `PiCode/Features/Composer/ComposerPasteHandler.swift`
- Modify: `PiCode/Models/Project.swift`（扩展 `Attachment` 支持折叠粘贴片段元信息 `lineCount`、`isPastedSnippet`）
- Modify: `PiCode/Features/Composer/ComposerTextView.swift`（拦截 `paste:` 与 `pasteAsPlainText:`）
- Modify: `PiCode/Features/Composer/ComposerView.swift`（粘贴片段芯片展示、Popover 预览、展开回光标处）
- Modify: `PiCode/Localizable.xcstrings`（补齐粘贴芯片、展开按钮等中英双语文案）
- Modify: `PiCode.xcodeproj/project.pbxproj`（如新增 `PiCodeTests` 单元测试 target，保留 `DEVELOPMENT_TEAM = 86R6A58X39`）
- Create: `PiCodeTests/ComposerTests.swift`（覆盖键位/IME、Token 高亮纯文本不变量、多行中间 `@` 触发、光标定位翻转、长文本粘贴折叠与 `⌥⇧⌘V` 直粘）
- Modify: `Tools/SmokeTest/run-composer.sh`（升级为一键运行 `xcodebuild test -only-testing:PiCodeTests/ComposerTests` + 结构检查）

**Interfaces:**
- Consumes: `ComposerTextView`、`ComposerKeyArbitrator`、`ComposerTriggerScanner`、`ComposerTokenHighlightPlugin`、`ComposerCompletionPanelController`（Task 5 & Task 6）、`Attachment` & `AttachmentLoader`（`Models/Project.swift`、`ComposerView.swift`）
- Produces:
  - `enum ComposerPasteDecision: Equatable { case insertPlainText(String), attachFiles([URL]), attachImage(Data, mimeType: String, fileName: String), foldTextSnippet(text: String, lineCount: Int, charCount: Int), fallbackToDefault }`
  - `enum ComposerPasteHandler`:
    - `static let foldLineThreshold = 20`
    - `static let foldCharThreshold = 2000`
    - `static func classify(fileURLs: [URL], imageData: Data?, plainText: String?, forcePlainText: Bool) -> ComposerPasteDecision`
  - `Attachment.pastedSnippet(text: String, index: Int) -> Attachment`（`kind: .text`，`isPastedSnippet: true`，`lineCount`）
  - 可一键执行的 `./Tools/SmokeTest/run-composer.sh`

- [ ] **Step 1: 实现 `ComposerPasteHandler` 与 `Attachment` 折叠片段支持**

1. `PiCode/Models/Project.swift`：在 `Attachment` 上补充 `var isPastedSnippet: Bool = false` 与 `var lineCount: Int? = nil`（默认兼容既有初始化点），`promptSnippet` 对 `isPastedSnippet == true` 保持清晰围栏输出（不带假 `@path`）。
2. `PiCode/Features/Composer/ComposerPasteHandler.swift`：实现 `classify(fileURLs:imageData:plainText:forcePlainText:)`：
   - `forcePlainText == true`（`⌥⇧⌘V`）且有 `plainText` → 直接 `.insertPlainText(plainText)` 绕过折叠；
   - 非空 `fileURLs` → `.attachFiles(fileURLs)`；
   - 非空 `imageData`（如截图 PNG/TIFF 转为 PNG 数据，限制 `<= AttachmentLoader.maxImageBytes`）→ `.attachImage(...)`；
   - `plainText` 行数 `> 20` 或字符数 `> 2000` → `.foldTextSnippet(...)`；
   - 否则 → `.fallbackToDefault`（走 `STTextView` 正常粘贴）。
3. `PiCode/Features/Composer/ComposerTextView.swift`：重写 `paste(_:)`（`forcePlainText: false`）与 `pasteAsPlainText(_:)`（`forcePlainText: true`），读取 `NSPasteboard.general` 并回调 `ComposerView`。
4. `PiCode/Features/Composer/ComposerView.swift`：
   - 接收 `.attachImage` / `.attachFiles` / `.foldTextSnippet` 追加到 `attachments`；
   - 在 `attachmentRow` 为 `isPastedSnippet` 渲染专用芯片（显示「Pasted text · N lines / 粘贴文本 · N 行」），点击弹出 Popover 展示全文预览并提供「展开回输入框」（插入当前光标位置并移除该芯片）与删除按钮。
5. `PiCode/Localizable.xcstrings`：补齐新增中英文案。

- [ ] **Step 2: 新增 `PiCodeTests` 单元测试 target 并编写 `ComposerTests.swift`（覆盖 Review Focus #3/#4/#5）**

在 `PiCodeTests/ComposerTests.swift` 编写 XCTest / Swift Testing 测试：
1. `testKeyArbitrationMatrix`：覆盖 `.returnKey` 与 `.commandReturn` 双模式下 `Return` / `Shift+Return` / `Option+Return` / `Command+Return` / `Escape` / 补全打开态；
2. `testIMEMarkedTextPreemptsSendAndSuggestion`：**Review Focus #3** — `hasMarkedText == true` 且 `suggestionsActive == true` 时，`Return`、`Tab`、`Up`、`Down`、`Escape` 均返回 `.passThrough`；
3. `testTriggerScannerMidTextAndHighlightNonMutation`：**Review Focus #4 & #5** —
   - 第 1 行 `@old.swift` + 第 2 行中间输入 `@new` 后面还有正文时，精确返回第 2 行触发区间；
   - 在真实 `STTextView` 实例加载 `ComposerTokenHighlightPlugin` 输入 `/review @README.md`，验证 `textContentStorage` 底层纯文本无变化、`undoManager?.undo()` 一步撤销文字（无多余属性步骤）、`highlightTokens` 匹配精确且跳过 `foo@bar.com`；
4. `testCompletionPanelPositioningFlipAndClamp`：验证顶部空间充足弹光标上方、顶部空间不足自动翻转光标下方、水平夹紧窗口边界；
5. `testPasteHandlerFoldingAndPlainTextBypass`：**Review Focus #5** — 20 行 / 2000 字符边界不折叠，21 行或 2001 字符折叠为 `.foldTextSnippet`，`forcePlainText == true`（`⌥⇧⌘V`）对 25 行返回 `.insertPlainText`；图片数据返回 `.attachImage`。

- [ ] **Step 3: 升级 `Tools/SmokeTest/run-composer.sh` 并运行全量 Composer + 本地化校验**

更新 `Tools/SmokeTest/run-composer.sh`（更新过时的源码断言以匹配 `STTextView` 与新的 `ComposerView` 结构，并调用 `xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -only-testing:PiCodeTests/ComposerTests`），然后执行：
- `./Tools/SmokeTest/run-composer.sh`
- `./Tools/SmokeTest/run-localization.sh`

Expected: 全部测试与本地化检查 PASS。

- [ ] **Step 4: 提交 Task 7**

```bash
git add PiCode PiCodeTests PiCode.xcodeproj Tools/SmokeTest/run-composer.sh
git commit -m "feat: add smart paste folding chips and STTextView composer test suite"
```

---

### Task 8: 回环 Mock Provider 与 `pi-rs` RPC 全链路冒烟回归及阶段 1 总验收

**Files:**
- Create: `Tools/SmokeTest/MockOpenAIServer.swift`
- Modify: `Tools/SmokeTest/RPCSmokeTest.swift`
- Modify: `Tools/SmokeTest/run.sh`

**Interfaces:**
- Consumes: `PiRPCClient`、`PiPaths`、`SessionIndex`、`PiSessionJSONLDecoder`、`ProjectTrustService`（Tasks 1–3）
- Produces:
  - `final class MockOpenAIServer: @unchecked Sendable`（基于 POSIX loopback socket 监听 `127.0.0.1:0`，支持 OpenAI `/v1/chat/completions` 流式 SSE 响应、可配置延迟用于 `abort`/`steer`/`follow_up`、以及 `compact` 摘要响应）
  - 零额度端到端 `./Tools/SmokeTest/run.sh`（覆盖只读 RPC + 写/流式 RPC + v4/v3 `switch_session`）

- [ ] **Step 1: 实现 `Tools/SmokeTest/MockOpenAIServer.swift`**

编写轻量零外部依赖的 loopback HTTP/SSE 服务器（支持 `POST /v1/chat/completions`）：
- 按请求正文中的指令关键字返回确定性流式 SSE 响应：
  - 普通回复：分片输出 `"Mock reply ok"` + `usage` + `[DONE]`；
  - 含 `"SLOW_TURN"`：分多片慢速输出（每片间隔 120ms），供测试中途 `steer`、`follow_up` 与 `abort`；
  - 压缩请求（含 compaction 提示）：返回固定摘要文本。
- 记录收到的请求数量与消息数组，供测试断言 `steer` / `follow_up` 确实按预期送达模型。

- [ ] **Step 2: 扩展 `Tools/SmokeTest/RPCSmokeTest.swift` 覆盖真实 `pi-rs` 全链路**

在隔离临时 `PI_AGENT_DIR`（写入指向 `http://127.0.0.1:<port>/v1` 的测试 `models.json` 与哑 `auth.json`，不触碰用户真实 `~/.pi/agent`）中启动真实本机 `pi --mode rpc --approve`，依次验证：
1. 基础只读与会话元操作：`get_state`、`get_available_models`、`get_commands`、`get_available_thinking_levels`、`get_session_stats`、`get_tree`、`bash`、`set_session_name`；
2. 对话流：`prompt`（断言收到 `agent_start` / `message_update` / `message_end` / `agent_end` 且落盘 v4 JSONL 可被 `SessionIndex` 正确解析标题与首条消息）；
3. 流中控制：`prompt("SLOW_TURN")` + `steer` + `follow_up` + 另起一轮 `prompt("SLOW_TURN")` + `abort`（断言 `abort` 成功返回且会话恢复空闲）；
4. 会话演化：`compact`、`fork`、`switch_session`（切换到刚生成的 v4 文件成功；切换到临时构造的旧版 v3 文件明确返回失败且当前会话不被破坏）。

- [ ] **Step 3: 运行阶段 1 全量验证门禁**

Run:
1. `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' build`
2. `./Tools/SmokeTest/run-harness.sh`
3. `./Tools/SmokeTest/run-paths.sh`
4. `./Tools/SmokeTest/run-trust-lock.sh`
5. `./Tools/SmokeTest/run-session-v4.sh`
6. `./Tools/SmokeTest/run-index.sh`
7. `./Tools/SmokeTest/run-json.sh`
8. `./Tools/SmokeTest/run-title.sh`
9. `./Tools/SmokeTest/run-extension.sh`
10. `./Tools/SmokeTest/run.sh`
11. `./Tools/SmokeTest/run-composer.sh`
12. `./Tools/SmokeTest/run-localization.sh`

Expected: 全部 PASS，且 `git diff PiCode.xcodeproj/project.pbxproj` 确认 `DEVELOPMENT_TEAM = 86R6A58X39` 与 `PBXFileSystemSynchronizedRootGroup` 完好。

- [ ] **Step 4: 提交 Task 8**

```bash
git add Tools/SmokeTest/MockOpenAIServer.swift Tools/SmokeTest/RPCSmokeTest.swift Tools/SmokeTest/run.sh
git commit -m "test: add loopback mock provider and end-to-end pi-rs RPC smoke coverage"
```
