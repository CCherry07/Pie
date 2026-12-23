# PieCore 统一会话引擎、远程隔离 Sidecar 与 macOS/iOS 远程工作台设计方案（Plan B）

**Date:** 2026-12-24
**Baseline:** `Pie@523765c` (`main`) · `pi-rs@f448c94c` (`main`)
**Selected Approach:** 方案 B — 将 `PiSessionController`、Transcript 引擎与解耦的 `WorkspaceBackend` 整体沉淀进 `PieCore`，同步升级 `pi-rs` Remote Gateway 接口（Branch 评审、已删除文件 Diff 修复、隔离远端 Sidecar），实现 macOS 与 iOS 共享单一核心会话引擎（不保留旧版 daemon 兼容分支）。

---

## 1. 意图与背景（Intent & Why）

当前 `Pie` 仓库内同时存在**两套平行的会话状态机与 Transcript 归约引擎**：

1. **macOS 本地/半远程引擎（`PiCode/`）**：
   - 5,685 行的 `PiSessionController.swift` + `TranscriptBuilder` + `ConversationTurnModel` + `ProcessFocusNarrator` + 34 个纯 `Foundation` 模型文件。
   - **已验证零 `AppKit` 依赖**，但把本地 `GitStatusService`、`GitCheckpointService`、`ProjectTrustService`、`ProjectFileIndex`、`SharedDocumentStore` 和 `PreferencesStore` 硬编码在控制器内部。
   - 结果导致 macOS 接入远程主机后只通了 `RemotePiRPCClient` 聊天流，右侧 Inspector（Review / Files）、Composer `@file` 补全、图片 `/v1/blobs` 上传、远端审批操作、后台会话 `Takeover`、远端 Sidecar 与删除均未接通。
2. **iOS / `PieCore` 远程引擎（`Packages/PieCore/`）**：
   - `RemoteSessionStore` + `RemoteTranscriptReducer` + `RemoteTranscriptTurns`（约 2,344 行）专门为 iOS 重新写了一套平行归约逻辑，而且 `PieCore` 里还另建了一份 `RemoteJSONValue` 与 `PiCode` 的 `JSONValue` 互相转换。
   - 每次 `pi-rs` 增加新 RPC 能力（如刚刚落地的 `suspend` / `continue_suspended` / `continue_stopped` / `resume_interrupted` / subagent 控制），两端都必须双写状态机和单测，长期维护漂移风险极高。

**为什么现在做方案 B**：
经过代码级依赖审计，`PiCode/Models/`（34 个文件）、`PiSessionController.swift`、`TranscriptBuilder.swift`、`TranscriptHistoryUtils.swift`、`ConversationTurnModel.swift`、`ProcessFocusNarrator.swift`、`DraftStore.swift`、`PiDiagnosticsLog.swift` 和 `RemotePiRPCClient.swift` **全部零 `AppKit` 依赖**，仅通过约 19 个清晰边界符号接触 macOS 宿主服务，且 `PieCore` 已经链接到 `PiCode`、`PiCodeTests`、`PiCodeIOS`、`PiCodeIOSTests` 全部 4 个 Xcode target。趁两套实现尚未继续分叉，把它们统一到 `PieCore` 的长期收益最高。

---

## 2. 目标、非目标与反目标

### Goals
1. **单一事实会话引擎**：macOS（本地、本机 Managed Daemon 同步、外部远程）与 iOS/iPadOS（远程）共用 `PieCore.PiSessionController`、同一套 `JSONValue`/`JSONScanner`、同一套 `RPCModels`/`PiEvent`、同一套 `ConversationTurnModel`/`ProcessFocusNarrator` 与 `DraftStore`。
2. **Runtime 传输与 Workspace I/O 正交解耦（架构决策）**：
   - 本地会话：`PiRPCClient`（本地子进程）+ `LocalMacWorkspaceBackend`
   - **本机 Managed Daemon 同步会话**（`syncNewSessionsViaLocalDaemon` / `isLocalManagedHost`）：`RemotePiRPCClient`（走本机回环 `pi-daemon`，支持 iPhone/iPad 实时接力）+ **`LocalMacWorkspaceBackend`**（保留 100% 本机 Mac 完整 IDE 能力：可编辑 `CodeEditSourceEditor`、Turn Checkpoints、多仓 Git、Commits/PR/Push、本地终端、Reveal in Finder、Browser MCP）
   - 外部远程主机 / iOS：`RemotePiRPCClient` + `RemoteWorkspaceBackend`
3. **macOS 远程工作台一等公民体验**：通过 `WorkspaceBackend` + `WorkspaceCapabilities`，让 macOS 连接远程 `pi-daemon` 时直接复用现有 `DiffReviewView`、`TurnDiffReviewView`、`GitCommitSheet`、`InspectorView`（Review 含 `Session` / `Uncommitted` / `Branch` 范围、Files 懒加载树与只读文件预览）、`ComposerView`（`@file` 搜索、`/v1/blobs` 图片附件、scope 权限门控）、**远端隔离 Sidecar**、**远端审批收件箱**、后台会话 **Takeover** 与远端会话删除。
4. **`pi-rs` Remote Gateway 同步升级（用户决策 1A + 远端隔离 Sidecar，不兼容旧版 daemon）**：
   - 修复 `git_diff` 在已删除文件上的路径校验 400 Bug；
   - 补齐只读分支接口（`GET /v1/workspaces/:id/git/branches`、`GET /v1/workspaces/:id/git/branch-changes`）；
   - 扩展 `POST /v1/sessions` 支持隔离远端 Sidecar（`sessionKind: "main" | "sidecar"`，默认 `"main"`，外加可选 `parentSessionId`），将 `sidecar` 的 JSONL 存在独立的 `<agent_dir>/daemon/sidecar-sessions/` 目录，不污染主会话列表与 `pi --resume`；
   - 客户端与 `pi-rs` daemon 同步升级，**不做旧版 daemon 能力位探测与兼容降级分支**（能力位仅用于区分本地 vs 远端拓扑以及设备角色 `scopes`）。
5. **双 Profile 原生支持（架构决策）**：`PieCore.PiSessionController` + `RemotePiRPCClient` 原生支持 `.background` 后台 Daemon 会话在 Take Over 前的实时只读观看（`DaemonSessionSnapshot` + `DaemonEvent` 流）与内联待审批（`pendingDaemonApprovals`），保证 Phase 4 下线 `RemoteSessionStore` / `RemoteTranscriptReducer` 时 iOS 零回归。
6. **分阶段原子可编译交付**：每阶段结束时 `pi-rs`（改动阶段）、`PieCore`、`PiCode`（macOS）、`PiCodeIOS`（iOS）编译、测试与本地化校验全部保持绿色。

### Non-Goals（本期明确不做）
- 不新增远程 PTY 流（`WSS /v1/pty/:id`）、远程 Turn Checkpoints（`/checkpoints`）、远程 `Commits` 历史列表或远程文件写盘保存（均留二期，本期按 `WorkspaceCapabilities` 清晰隐藏/只读降级）。
- 不把 iOS 对话渲染改成 `WKWebView`：`PiCodeIOS` 继续使用原生 SwiftUI `IOSConversationView` + `IOSMarkdownView`，底层数据源切换为 `PieCore.PiSessionController` + `ConversationTurnModel`。
- 不把 macOS 专属的 `AppState`、`SidecarCoordinator`、`BrowserCoordinator`、`TerminalSessionManager`、`SharedDocumentStore`、`CodeEditSourceEditor`、`STTextView` 迁入 `PieCore`。
- 不改 Bundle ID、不引入 Sparkle、不拆多主窗口 `WindowGroup`（后续独立专项）。

### Anti-Goals（绝对避免的失败模式）
- **禁止外部远程会话触碰本机磁盘**：当 `!workspaceCapabilities.contains(.localFilesystem)` 时，绝不允许 `FileManager.default`、本机 `git` 进程、`ProjectTrustService`、`ProjectFileIndex`、`SharedDocumentStore` 或本地 `Sidecar` 子进程去读取/修改当前 Mac 的本地路径。
- **禁止本机 Managed Daemon 同步模式退化**：开启 `syncNewSessionsViaLocalDaemon` 后，本机 Mac 会话绝不能丢掉本地编辑保存、Turn Checkpoints、多仓 Git、Commits/PR 或本地终端能力。
- **禁止在 RPC/Session 解析路径引入递归 `JSONDecoder` 栈溢出**：统一后的 `JSONValue` 必须保留 `JSONScanner` 显式栈解码路径，保护深层 Session Tree 在 macOS 与 iOS 上均不爆栈。
- **禁止对 `.background` 会话发送会被拒的 `pi-rpc` 命令**：在用户点击 Take Over 前，控制器不得向后台租约会话发 `get_state` / `get_messages` 等会返回 `"call takeover first"` 的 RPC。
- **禁止跨语言回归**：`en` / `zh-Hans` 双语动态切换（无需重启）在 `PieCore`、macOS、iOS 三端必须 100% 正常工作并通过 `verify-localization.py`。

---

## 3. 约束条件（Constraints）

- **平台与工具链**：
  - `Packages/PieCore/Package.swift`：`swift-tools-version: 6.0`，`platforms: [.macOS(.v15), .iOS(.v18)]`，Swift 6 Strict Concurrency 零警告。
  - `PiCode`（macOS 27.0）、`PiCodeIOS`（iOS 18.0），使用 Xcode synchronized root groups，四个 target 均已链接 `PieCore`。
  - `pi-rs`：Rust workspace（`domains/daemon`），修改 `main` 提交前按仓库规范执行全量 `cargo test --workspace` + `cargo clippy -p pi-daemon --tests`。
- **零 UI 框架耦合**：`PieCore` 只能 import `Foundation`、`Observation`、`CryptoKit`、`Security`、`Network`、`Synchronization`、`os` 等基础框架，**严禁 `import AppKit` / `import UIKit` / `import SwiftUI`**。
- **同步升级约定**：`Pie` 与 `pi-rs` Remote Gateway 同步演进，不需要为旧版 `pi-daemon` 保留降级探测或双路径兜底代码；能力门控仅区分「本地 vs 外部远端」以及设备授权角色（`owner` / `approver` / `observer` 的 `scopes`）。

---

## 4. 方案对比与选型（Approaches）

| 方案 | 核心思路 | 优点 | 缺点与取舍 |
| --- | --- | --- | --- |
| **方案 A** | 在 `PiCode` 内加轻量 `SessionWorkspaceBackend` 适配层，不迁移 `PiSessionController` | 改动小、本地零扰动、最快补齐 macOS 远程体验 | macOS 与 iOS 继续维护两套平行会话引擎，每次新 RPC 能力都要双写 |
| **方案 B（已选定）** | 将模型、Transcript 引擎、正交解耦的 `WorkspaceBackend` 与 `PiSessionController` 分阶段整体迁入 `PieCore`；同步补齐 `pi-rs` 分支评审/删文件修复/隔离远端 Sidecar 增量接口；先接通 macOS 远程工作台，再将 `PiCodeIOS` 收敛到同一引擎并下线重复代码 | 彻底消除双引擎分叉；macOS 本地、本机同步、外部远程与 iOS 共享一套状态机与单测；`JSONScanner` 同步保护 iOS 避免深层 JSON 栈溢出；远端体验与本地对齐（含 Branch Diff 与隔离 Sidecar） | 需要 5 个清晰阶段渐进落地并做好 `public` 边界与能力位拆分 |
| **方案 C** | 不改 macOS Inspector，直接把 iOS 独立 Sheet 移植到 macOS | 工期最短 | 与 macOS 原生右栏 Inspector / Diff / 批注 / Sidecar 割裂 |

---

## 5. 目标架构与模块分层

```mermaid
flowchart TD
    subgraph Mac["PiCode (macOS App · AppKit + SwiftUI)"]
        MUI["Sidebar / ConversationView / ComposerView / InspectorView / DiffReviewView / RemoteApprovalsPopover / Sidecar"]
        MSTATE["AppState + Coordinators (Sidecar / Browser / Inspector / Subagent)"]
        MRUN["LocalMacRuntimeFactory (PiRPCClient)"]
        MLOCAL["LocalMacWorkspaceBackend (Git / Checkpoints / Trust / FileIndex / SharedDocs)"]
        MPREF["PreferencesStore : SessionPreferencesPort"]
    end

    subgraph IOS["PiCodeIOS (iOS/iPadOS App · UIKit + SwiftUI)"]
        IUI["IOSHostsView / IOSSessionsView / IOSConversationView / IOSComposerView / IOSWorkspaceInspectorSheet / IOSApprovalsView"]
        ISTATE["IOSAppModel"]
        IPREF["IOSSessionPreferences : SessionPreferencesPort"]
    end

    subgraph Core["Packages/PieCore (Pure Swift 6 · macOS 15+ / iOS 18+ · Zero AppKit/UIKit)"]
        CTRL["PiSessionController (Unified @Observable @MainActor Engine · Interactive + Background Profiles)"]
        TRANS["TranscriptBuilder + TranscriptHistoryUtils + ConversationTurnModel + ProcessFocusNarrator + SessionWriteDiffBuilder"]
        BACKEND["WorkspaceBackend Protocol + WorkspaceCapabilities + RemoteWorkspaceBackend"]
        RUNTIME["AgentRuntime Protocol + SessionRuntimeFactory + RemotePiRPCClient + HarnessDescriptor + DraftStore + PiDiagnosticsLog + PiSessionJSONLDecoder"]
        NET["RemoteConnectionSupervisor + RemoteGatewayClient + RemoteHostStore + RemoteHostDashboardStore + RemoteBonjourBrowser"]
        MODEL["Unified JSONValue/JSONScanner + RPCModels + PiEvent + TranscriptItem + Permission/ExtensionUI/Git/Workspace Models"]
        LOC["PieCoreLocalization (Bundle.module Localizable.xcstrings + runtime Locale)"]
    end

    subgraph Server["pi-rs Remote Gateway (domains/daemon)"]
        GW["Existing v1 REST/WS + git/branches & branch-changes + Deleted-File Diff Fix + Isolated Sidecar Sessions"]
    end

    MUI --> MSTATE --> CTRL
    MSTATE --> MRUN
    MSTATE --> MLOCAL
    IUI --> ISTATE --> CTRL
    CTRL --> TRANS
    CTRL --> BACKEND
    CTRL --> RUNTIME
    CTRL --> MODEL
    CTRL --> LOC
    MRUN -. implements .-> RUNTIME
    MLOCAL -. implements .-> BACKEND
    BACKEND --> NET
    RUNTIME --> NET
    NET -->|"HTTPS + WSS"| GW
    MPREF -. implements .-> CTRL
    IPREF -. implements .-> CTRL
```

### 5.1 三种会话运行拓扑（Runtime 与 Workspace 正交组合）

| 会话场景 | `AgentRuntime` 传输层 | `WorkspaceBackend` I/O 层 | 能力特征 |
| --- | --- | --- | --- |
| **macOS 纯本地会话** | `PiRPCClient`（本地子进程） | `LocalMacWorkspaceBackend` | 全量本地能力（编辑保存、Checkpoints、多仓 Git、PR、本地终端、本地 Sidecar、Browser MCP） |
| **macOS 本机 Managed Daemon 同步会话**（`isLocalManagedHost == true`） | `RemotePiRPCClient`（回环连接本机 `pi-daemon`） | `LocalMacWorkspaceBackend` | **保留全部本机 Mac IDE 能力**（编辑保存、Checkpoints、多仓 Git、PR、本地终端、本地 Sidecar），同时实现 iPhone/iPad 实时同步与审批 |
| **macOS 外部远程主机 / iOS 远程会话** | `RemotePiRPCClient`（跨网连接远端 `pi-daemon`） | `RemoteWorkspaceBackend` | 零本机磁盘触碰；全套远端 Git（含 Branch）、远端只读 Files、`@file`、`/v1/blobs`、远端审批、后台 Takeover、隔离远端 Sidecar（按服务端能力位与设备 `scopes` 门控） |

### 5.2 文件归属与迁移清单

| 类别 | 迁入 `Packages/PieCore/Sources/PieCore/` | 留在 `PiCode/`（macOS 专属） | Phase 4 下线删除 |
| --- | --- | --- | --- |
| **JSON & 协议模型** | `JSONValue`, `JSONScanner`, `RPCModels`, `PiEvent`, `TranscriptItem`, `PermissionModels`, `ExtensionUI`, `ContextBudgetSnapshot`, `CodemodeNestedCall`, `SubagentSession`, `VisualReplyModels`, `PromptContext`, `ReviewAnnotation`, `WorktreeModels`, `GitWorkspaceModels`, `WorkspaceModels`, `DiffReviewModels`, `DiffEnhancementModels`, `SessionTurnDiffModels`, `Project`（含 `Attachment`, `ProjectIdentity`, `SessionRef` 等纯值类型） | `FileIconResolver`, `FileRenderModels`, `InspectorWorkspace`, `MenuBarSummary`, `BrowserModels`, `BrowserMCPModels`, `SpeechDictationModels`, `ProjectScriptModels`, `UXPolicies`, `UsageBudgetModels`, `Provider*` | `RemoteJSONValue.swift`（由 `JSONValue` 取代，保留 `public typealias RemoteJSONValue = JSONValue` 过渡） |
| **Harness 与 Runtime 契约** | `HarnessID`, `HarnessCapabilities`, `HarnessDescriptor`, `HarnessInstallation`, `HarnessLaunch`, `AgentRuntime`（协议 + `SessionRuntimeFactory` 协议）, `RemotePiRPCClient` | `HarnessDiscoveryService`, `HarnessInstallService`, `HarnessInstallEnvironment`, `HarnessRegistry`, `HarnessUpdateChecker`, `PiProcess`, `PiRPCClient`, `LocalMacRuntimeFactory` | — |
| **状态机与 Transcript** | `PiSessionController`, `TranscriptBuilder`, `TranscriptHistoryUtils`, `ConversationTurnModel`, `ProcessFocusNarrator`, `SessionWriteDiffBuilder`, `PiSessionJSONLDecoder`, `DraftStore`, `PiDiagnosticsLog`, `CanonicalPath`（从 `SessionIndex.swift` 抽离） | `TranscriptWebPayload`, `TranscriptWebTemplate`, `TranscriptWebView` | `RemoteSessionStore.swift`, `RemoteTranscriptReducer.swift`, `RemoteTranscriptTurns.swift` |
| **Workspace Backend** | `WorkspaceBackend` 协议、`WorkspaceCapabilities`、`RemoteWorkspaceBackend`、`SessionPreferencesPort`、`PieCoreLocalization` | `LocalMacWorkspaceBackend`（封装 `GitStatusService`, `GitWriteService`, `GitCheckpointService`, `CheckpointCatalogStore`, `GitRepositoryDiscoveryService`, `ProjectTrustService`, `ProjectFileIndex`, `SharedDocumentStore`, `BrowserMCPBridge`） | — |

---

## 6. `pi-rs` Remote Gateway 升级设计（Phase 0.5）

所有改动限定在 `pi-rs/domains/daemon/src/{interactive,remote}/` 与对应集成测试：

### 6.1 修复已删除文件的 `git_diff` 路径约束
- 问题：当前 `workspace_api::git_diff` 对指定 `file` 参数调用 `resolve_confined_path` → `fs::canonicalize`，当目标文件在工作区已被删除（`git status` 中为 `D`）时文件不存在，直接返回 HTTP 400。
- 修复：在 `workspace_api.rs` 新增 `resolve_confined_git_path(root: &Path, relative: &str) -> Result<String, DaemonError>`：
  - 拒绝绝对路径、空路径与任何 `Component::ParentDir`（`..`）；
  - 沿父目录向上找到最近的已存在祖先目录执行 `fs::canonicalize`，校验其严格位于 `canonical_root` 之内（防止经由符号链接目录逃逸），再返回规范化的相对路径给 `git diff -- <rel>`；
  - 对未跟踪文件（untracked）在 `scope=uncommitted` 时如实生成标准 synthetic unified diff（与 `GitStatusService.untrackedDiff` 行为对齐），不再返回空串。

### 6.2 只读 Branch 评审接口
1. **`GET /v1/workspaces/{workspace_id}/git/branches`**（Scope: `GitRead`）：
   ```json
   {
     "workspaceId": "proj_...",
     "currentBranch": "feat/xyz",
     "defaultBaseRef": "main",
     "branches": ["main", "feat/xyz", "origin/main"]
   }
   ```
   - `defaultBaseRef` 解析策略对齐 macOS `GitStatusService.resolveDefaultBaseRef`（优先 `origin/HEAD` → `main` → `master` → `HEAD`）。
2. **`GET /v1/workspaces/{workspace_id}/git/branch-changes?base=<ref>`**（Scope: `GitRead`）：
   ```json
   {
     "workspaceId": "proj_...",
     "baseRef": "main",
     "files": [
       { "path": "src/lib.rs", "status": "modified", "staged": false, "unstaged": true, "additions": 12, "deletions": 3 }
     ]
   }
   ```
   - 底层使用 `git diff --name-status -z <base>...HEAD` + `--numstat -z <base>...HEAD`，`base` 省略时自动回退到 `defaultBaseRef`；校验 `base` 非 `-` 开头防止 git flag 注入。
   - 同步增强 `GET /v1/workspaces/{workspace_id}/git/diff?scope=branch&base=<ref>&file=<path>`：`base` 省略时同样自动回退到 `defaultBaseRef`（不再静默 `HEAD...HEAD` 返回空）。

### 6.3 隔离远端 Sidecar 会话
1. 扩展 `CreateInteractiveSessionRequest`（`POST /v1/sessions`）：
   ```rust
   #[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
   #[serde(rename_all = "snake_case")]
   pub enum SessionKind {
       #[default]
       Main,
       Sidecar,
   }

   // CreateInteractiveSessionRequest 新增字段：
   #[serde(default)]
   pub session_kind: SessionKind, // JSON: "sessionKind": "main" | "sidecar"（省略时默认 "main"）
   #[serde(default)]
   pub parent_session_id: Option<String>,
   ```
2. **存储与列表隔离**：
   - `InteractiveSessionManager` 维护独立目录 `<agent_dir>/daemon/sidecar-sessions/`（与主 `sessions_dir` 彻底分离）。
   - 当 `session_kind == SessionKind::Sidecar` 时：
     - JSONL 文件分配在 `sidecar-sessions/` 下，并在 session header metadata 写入 `"pi-rs.session-kind": "sidecar"` 与可选 `"pi-rs.parent-session-id"`；
     - `InteractiveSessionEntry` 记录 `session_kind: SessionKind`；
     - **`list_unified_sessions()` 默认仅返回 `session_kind == SessionKind::Main` 的会话**（且 `discover_jsonl_files(&self.sessions_dir)` 永远扫不到 `sidecar-sessions/`），确保 macOS 侧边栏、iOS 会话列表、`pi --resume` 完全不被 Sidecar 线程污染；
     - Sidecar 会话仍完全支持 `WSS /v1/ws` 订阅/流式事件/RPC 命令、`DELETE /v1/sessions/{id}` 删除，以及重新按 `session_id` 打开（`open_session` 在主目录未命中时查找 `sidecar-sessions/`）。
   - 新增 `POST /v1/sessions/{session_id}/promote`（Scope: `SessionWrite`）：将 `sidecar` 会话 JSONL 原子迁入主 `sessions_dir` 并将 `session_kind` 切换为 `Main`（支持 macOS 现有 Sidecar "Promote to Main Session" 动作在远端也能一键生效）。
3. `/v1/host/info` 的 `capabilities` 保持如实上报（含 `"git_branch_review"` 与 `"isolated_sidecar"` 便于诊断展示），但客户端不再维护旧版 daemon 缺能力降级分支。

---

## 7. 客户端核心协议与统一状态机设计（`PieCore`）

### 7.1 `JSONValue` 与 `JSONScanner` 统一
- 将 `PiCode/Models/JSONValue.swift` 与 `JSONScanner.swift` 迁入 `PieCore` 并改为 `public`。
- 在 `PieCore` 中提供 `public typealias RemoteJSONValue = JSONValue`，补齐 `encodedData(prettyPrinted:)` 与基于 `JSONScanner` 的非递归 `decode(from:)`，消除 `RemotePiRPCClient` 中的 `toRemoteJSONValue()` / `JSONValue(remote:)` 整树深拷贝开销。

### 7.2 `RemoteSessionTarget` 与能力位派生
```swift
public struct RemoteSessionTarget: Sendable, Hashable {
    public let hostID: String
    public let hostDisplayName: String
    public let sessionID: String
    public let workspaceID: String?
    public let cwd: String
    public let initialProfile: RemoteSessionProfile
    public let isLocalManagedDaemon: Bool
    public let grantedScopes: Set<RemoteScope>
    public let hostCapabilities: HostCapabilities
    public let supervisor: RemoteConnectionSupervisor
}
```
- `workspaceID` 解析规则：按 `rootPath` 最长前缀匹配服务端 `projects` 中的 `proj_*` / `ws_*` ID；若尚未加载则首次访问工作区 API 时懒刷新一次 `client.listProjects()` 解析，仍无匹配时降级为“仅对话模式”。
- 控制器统一派生只读权限属性（本地会话默认全 `true`，远端会话按 `grantedScopes` 计算）：`canWriteSession`、`canDecideApprovals`、`canChangePermissionMode`、`canReadGit`、`canWriteGit`、`canReadFiles`。

### 7.3 Runtime 与 WorkspaceBackend 正交协议
- **`SessionRuntimeFactory`（`Sendable`）**：独立负责构建 `any AgentRuntime`（`LocalMacRuntimeFactory` 返回 `PiRPCClient`；`RemoteRuntimeFactory` 返回 `RemotePiRPCClient`）。
- **`WorkspaceCapabilities`（`OptionSet`）**：
  - `.localFilesystem`、`.gitStatusAndDiff`、`.gitBranchReview`、`.gitHunkWrite`、`.gitCommit`、`.gitBranchSwitchAndCommits`、`.gitWorktrees`、`.turnCheckpoints`、`.fileTreeAndRead`、`.fileSearch`、`.blobAttachments`、`.localProjectTrust`、`.localSessionHistory`、`.backgroundTakeover`、`.isolatedSidecar`。
- **`WorkspaceBackend`（`AnyObject, Sendable`）**：只管工作区 I/O（Git 状态/Diff/Branch/Hunk/Commit、文件树/只读文件读取/`@file` 搜索、图片附件预处理 `/v1/blobs` vs inline base64、本地 Trust/Checkpoints/外部编辑缓冲通知、远端 Takeover 与隔离 Sidecar 创建/提升/删除），**不再绑定 `makeRuntime`**。
- `RPCCommand.prompt` / `.steer` / `.followUp` 新增可选 `blobIds: [String] = []`，远端图片经 `POST /v1/blobs` 上传后只传 `blobIds`，由服务端 `expand_command_blob_ids` 自动展开。

### 7.4 统一 `PiSessionController` 对 `.background` 会话的双 Profile 支持
为确保 Phase 4 下线 `RemoteSessionStore` / `RemoteTranscriptReducer` 后 iOS 零回归，同时让 macOS 也能直接预览并接管远端后台 Daemon 会话：
1. `RemotePiRPCClient` 扩展回调：
   - `onSnapshotSynced: ((RemoteSessionProfile, UInt64, UInt64, JSONValue) -> Void)?`（携带 `profile`、`epoch`、`seq` 与完整 snapshot）
   - `onDaemonEvent: ((JSONValue) -> Void)?`（透传 `WsServerFrame::DaemonEvent`）
2. `PiSessionController` 新增只读可观察状态：
   - `private(set) var sessionProfile: RemoteSessionProfile = .interactive`
   - `private(set) var pendingDaemonApprovals: [RemotePendingApproval] = []`
   - `var isBackgroundDaemonSession: Bool { sessionProfile == .background }`
3. 行为契约：
   - 当 `remoteTarget.initialProfile == .background` 或 `onSnapshotSynced` 收到 `profile == .background` 时：
     - **跳过 `refreshAll()` 的所有 `pi-rpc` 命令**（避免触发 `"call takeover first"`）；
     - 直接从 `DaemonSessionSnapshot` 填充 `transcript` 历史消息与 `pendingDaemonApprovals`；
     - 实时归约 `DaemonEvent`（`TextDelta`、`ThinkingDelta`、`MessageAdded`、`ToolStart`、`ToolEnd`、`ApprovalRequested`、`ApprovalResolved`、`RunStarted`、`RunFinished`）到同一套 `TranscriptItem` 流，macOS 与 iOS 渲染管线零特判；
   - 提供 `resolveDaemonApproval(id:action:note:)`（调用 `supervisor.resolveDaemonApproval`）与 `takeoverBackgroundSession()`（调用 `POST /v1/sessions/:id/takeover`，成功后切 `sessionProfile = .interactive` 并执行标准 `refreshAll()` 接管为完整交互会话）。

### 7.5 `SessionPreferencesPort` 与 `PieCoreLocalization`
- **`SessionPreferencesPort`**（`@MainActor public protocol`）：仅暴露 `PiSessionController` 实际读写的 8 项配置；macOS 由 `PreferencesStore` 遵循，iOS 由轻量 `IOSSessionPreferences` 遵循。
- **`PieCoreLocalization`**：`Packages/PieCore` 启用 `defaultLocalization: "en"` + `Sources/PieCore/Resources/Localizable.xcstrings`，提供线程安全的 `PieCoreL10n`（`Synchronization.Mutex<Locale>` + `String(localized: ..., bundle: .module, locale: ...)`），由 macOS `AppLocalization` 和 iOS `IOSLocalization` 同步运行期语言，并接入 `verify-localization.py` 三端校验。

---

## 8. macOS 远程工作台与隔离 Sidecar UX 规格（Phase 3）

1. **Inspector `Review`（`ChangesPane` / `DiffReviewView` / `TurnDiffReviewView` / `GitCommitSheet`）**：
   - 外部远端会话拉取远端 Git 变更列表与单文件 Unified/Split Diff（含已删除与未跟踪文件）。
   - `ReviewScopePickers` 按 `workspaceCapabilities` 自动呈现：`Session`、`Uncommitted`（Working Tree / Staged）与 `Branch`（含默认 base ref 与分支选择器）；自动隐藏远端暂不支持的 `Commits` 与 `Turn Checkpoints`。
   - Hunk `Stage / Unstage / Revert` 与 `Commit` 按 `canWriteGit` + `workspaceCapabilities` 自动启用或灰显；远端 Commit Sheet 隐藏本地 `gh pr` / `git push` 并明确标示「在 `<HostName>` 上提交」。
2. **Inspector `Files` 与只读远端预览**：
   - `!workspaceCapabilities.contains(.localFilesystem)` 时渲染 `RemoteFilesTreeView`（懒展开目录、筛选、隐藏文件开关、刷新、叠加远端 Git 徽章）。
   - 点击文件或对话内 `path:line` 链接打开只读 `RemoteFilePreviewTab`（语法高亮、行号、截断提示、跳行、划词批注、`Quote in Main Chat`，以及当 `canWriteSession` 时的 `Ask Sidecar`），明确显示 `Read-only · <HostName>`，完全不触碰 `SharedDocumentStore`。
3. **Composer（`ComposerView`）**：
   - `@file` 走 `controller.searchWorkspaceFiles(query:)`（远端 120ms 防抖 + 任务取消）。
   - 图片附件走 `workspaceBackend.preparePromptImages(...)`（远端 `/v1/blobs` → `blobIds`；失败保留草稿并提示）。
   - `!canWriteSession`（`observer`）显示只读提示条；`isBackgroundDaemonSession` 时在 Composer 上方展示后台会话条（含内联 `pendingDaemonApprovals` 审批操作与一键 **Take Over** 按钮）。
4. **远端隔离 Sidecar（`SidecarCoordinator` + `SidecarSessionStore`）**：
   - 本机纯本地会话与本机 Managed Daemon 同步会话（`.localFilesystem`）：保持现有本地 Sidecar 逻辑零变化。
   - 外部远端会话：
     - 当 `canWriteSession` 时，`SidecarCoordinator` 通过 `POST /v1/sessions { cwd, workspacePreset, sessionKind: "sidecar", parentSessionId }` 在远端创建隔离 Sidecar 会话，用 `RemotePiRPCClient` + `RemoteWorkspaceBackend` 驱动，并在 `SidecarBinding` 持久化 `remoteHostID` + `remoteSidecarSessionID`；支持浮窗/停靠/独立窗口、引用主会话上下文摘要、Promote to Main Session（`POST /v1/sessions/:id/promote`），并在主会话删除或 Sidecar 清除时调 `DELETE /v1/sessions/:id`。
     - 当当前设备为只读 `observer`（`!canWriteSession`）时，隐藏 Sidecar 入口与「Ask Sidecar」，保留只读浏览。
5. **统一远端审批收件箱与远端会话管理**：
   - 点击 `SidebarRemoteHostsGroup`、`MobilePairingPopoverView`、`RemoteHostsSettingsView` 中的待审批红点打开 `RemoteApprovalsPopoverView`：统一展示交互权限审批（点击直达对应会话）与后台 Daemon 审批（直接 Approve / Approve Session / Reject + 备注，调 `supervisor.resolveDaemonApproval` 后刷新 `RemoteHostsCatalog`）。
   - 远端会话右键菜单补齐：**Take Over**（仅 `background` 会话显示）与 **Delete Session…**（二次确认，调 `DELETE /v1/sessions/:id` 并关闭已打开 controller）。

---

## 9. iOS 收敛到统一 `PiSessionController`（Phase 4）

- `IOSAppModel` 用 `[String: PiSessionController]` 替换 `[String: RemoteSessionStore]`（通过 `RemoteRuntimeFactory` + `RemoteWorkspaceBackend` + `IOSSessionPreferences` + `DraftStore` 组装）。
- `IOSConversationView`、`IOSComposerView`、`IOSWorkspaceInspectorSheet` 全部改读统一 `PiSessionController`（复用 `ConversationTurnModel`、`ProcessFocusNarrator`、`pendingDaemonApprovals`、`pendingPermissionRequests`、`dialogs`、暂停/继续/中断恢复、Branch/Uncommitted Git 与 Files）。
- 全部迁移且 `PiCodeIOSTests` 全绿后，删除 `RemoteSessionStore.swift`、`RemoteTranscriptReducer.swift`、`RemoteTranscriptTurns.swift` 及重复单测。

---

## 10. 分阶段交付与验证门禁

| 阶段 | 仓库与范围 | 退出验收标准 |
| --- | --- | --- |
| **Phase 0（前置基线）** | `Pie`：提交已完成的 11 处 `zh-Hans` 本地化补齐与 2 处 Swift 6 `@MainActor` 警告修复，补跑当前 `523765c` 回归 | `PieCore` `swift test` + `PiCode` & `PiCodeIOS` `xcodebuild test` + 双端 `verify-localization.py` 全绿，零 Swift 6 并发警告 |
| **Phase 0.5（`pi-rs` 增量补丁）** | `pi-rs/domains/daemon`：修复 deleted-file `git_diff` 400 + 新增 `git/branches` & `git/branch-changes` + 新增隔离远端 Sidecar（`sessionKind: "main" \| "sidecar"`、`sidecar-sessions/`、`promote`）与能力位广播 | `cargo clippy -p pi-daemon --tests -- -D warnings` + `daemon_remote_gateway` 新集成测试（删文件 diff、分支列表与变更、隔离 Sidecar 不污染 `GET /v1/sessions` 且可订阅/promote/delete）+ 全量 `cargo test --workspace` 通过 |
| **Phase 1（Pure Core 抽离）** | `Pie`：将纯 Foundation 模型、`JSONValue`/`JSONScanner`（统一 `RemoteJSONValue`）、`Harness` 契约、`DraftStore`、`PiDiagnosticsLog`、`PiSessionJSONLDecoder`、`CanonicalPath`、`PieCoreLocalization` 迁入 `PieCore` | `swift test`（含 `JSONScanner` 深嵌套单测）+ `PiCode` & `PiCodeIOS` 全量编译测试通过；三端 `verify-localization.py` 0 错误 |
| **Phase 2（正交 Runtime + `WorkspaceBackend`）** | `PieCore` 新增 `SessionRuntimeFactory`、`WorkspaceBackend`、`WorkspaceCapabilities`、`RemoteWorkspaceBackend`（含 branch、deleted-file、isolated sidecar、blobs）、`SessionPreferencesPort`；`PiCode` 实现 `LocalMacRuntimeFactory` + `LocalMacWorkspaceBackend`（本机 Managed Daemon 组合 `RemotePiRPCClient` + `LocalMacWorkspaceBackend`） | `PieCoreTests` 覆盖 `RemoteWorkspaceBackend` 全端点 mock 测试与权限/能力位门控；macOS 本地与本机 Managed Daemon 零退化 |
| **Phase 3（`PiSessionController` 进 `PieCore` + macOS 远程工作台 + 远端隔离 Sidecar）** | 将 `PiSessionController`（含 `.background` 双 Profile 与 `pendingDaemonApprovals`）、Transcript 引擎与 `RemotePiRPCClient` 迁入 `PieCore`；打通 macOS 远程 Review（含 Branch）、Files 只读预览、`@file`、Blobs、远端隔离 Sidecar、审批收件箱、Takeover 与 Delete | `PieCoreTests` 跑通 `PiSessionController`（本地 mock、外部远程、后台会话接管前/后）；`PiCodeTests` 新增远端工作台、隔离 Sidecar、本机同步模式不降级、零本地磁盘触碰测试全绿 |
| **Phase 4（`PiCodeIOS` 收敛与下线旧引擎）** | `PiCodeIOS` 全面切换到 `PieCore.PiSessionController` + `RemoteWorkspaceBackend`；删除 `RemoteSessionStore`、`RemoteTranscriptReducer`、`RemoteTranscriptTurns` | `PiCodeIOSTests` + `PieCoreTests` + `PiCodeTests` + 三端 `verify-localization.py` 全绿；全仓仅剩一套会话引擎与一套 `JSONValue` |

---

## 11. 留给实施者的细节（Left to the Builder）

- `Packages/PieCore/Sources/PieCore/` 内部子目录划分（`Models/`、`Protocol/`、`Runtime/`、`Session/`、`Backend/`、`Localization/`）。
- `@file` 远程搜索精确防抖时间（建议 100–150ms）与短时目录树缓存策略。
- `RemoteApprovalsPopoverView` 与 `RemoteFilePreviewTab` 的具体 SwiftUI 间距、配色与空状态排版细节（遵循现有 `AppTheme` 与 Liquid Glass 规范）。
- Phase 0.5–4 每个子任务的拆分粒度与 mock HTTP/WS 测试脚手架实现。
