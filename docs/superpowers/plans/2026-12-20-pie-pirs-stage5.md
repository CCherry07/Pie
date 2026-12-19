# Pie（PiCode）阶段 5 实施计划：原生内嵌开发浏览器面板、多形态零重载窗口与人机可视化调试闭环

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在纯 `Pie`（`PiCode`）侧（不修改 `pi-rs`、不新增第三方 SPM 依赖）集成基于 `WKWebView` 的原生 macOS 27 开发浏览器面板（Phase 1 + Phase 2）：支持右栏 Inspector 多标签与单实例独立弹窗之间零重载共享活体 `WKWebView`、本地开发地址自动分流与终端 Dev Server 端口嗅探、按项目隔离的登录态 Profile、Console/Network 诊断抽屉、Isolated-World 元素吸管（含 React/Vue 源码线索）以及全视口/局部截图直插 Main / Sidecar Composer 与 Stage 4 `ReviewAnnotation` 闭环，并为 Phase 3 预留 `BrowserAutomationHost` 接口接缝。

**Architecture:** 先在零第三方依赖层建立浏览器纯模型、URL 规范化、终端本地端口嗅探器、Bridge 解析器、ATS 配置及 `InspectorTab.browser(id:)` / `AnnotationSource.browser(...)` 扩展；随后构建与 `TerminalSessionManager` 同构的 `BrowserSessionManager`、`PiWebView`（双世界 JS 注入 + 防泄漏弱代理 + Loopback 自签名证书确认）与零重载 `BrowserWebViewHost`；接着接入右栏 Inspector 标签、焦点感知快捷键仲裁、动态宽度协商与单实例 `BrowserWindowScene`；再打通 Markdown/Terminal 链接分流与端口嗅探；最后落地诊断抽屉、Element Picker、编程式图片附件注入（带 Undo）、Settings 偏好与全量双语验证守卫。

**Tech Stack:** Swift 6.0、SwiftUI & AppKit（`MacOSX27.3.sdk` / `MACOSX_DEPLOYMENT_TARGET = 27.0`）、系统原生 `WebKit`（`WKWebView`、`WKUserContentController`、`WKContentWorld`、`WKWebsiteDataStore`、`WKUIDelegate`、`WKNavigationDelegate`）、现有 `SwiftTerm` 1.21.0、`Textual` 0.5.0、`CodeEditSourceEditor` 0.15.2、`STTextView` 2.4.1、`KeyboardShortcuts` 3.1.0+（**零新增 SPM 依赖**）。

**Spec:** [docs/superpowers/specs/2026-12-20-pie-pirs-stage5-design.md](../specs/2026-12-20-pie-pirs-stage5-design.md)

---

## Global Constraints

- **分支与前置条件：** 本计划在 Stage 4（`feat/pirs-workbench-stage4`）合入 `main` 后，基于最新 `main` 切出 `feat/pirs-workbench-stage5` 执行；实施过程中不修改 `pi-rs` 仓库任何文件。
- **工具链与工程规则：** `MACOSX_DEPLOYMENT_TARGET = 27.0`、`SWIFT_VERSION = 6.0`、Xcode 27.3、`DEVELOPMENT_TEAM = 86R6A58X39`；所有 `xcodebuild` 命令必须携带 `-skipPackagePluginValidation`。`PiCode.xcodeproj` 使用 `PBXFileSystemSynchronizedRootGroup`，文件放入 `PiCode/` 与 `PiCodeTests/` 自动纳入对应 target。
- **零第三方依赖边界：** `PiCode/{Models,Harness,Services,Shared}/` 与 `PiCode/App/AppState.swift` 严禁引入第三方 SPM 依赖（允许系统框架 `Foundation`、`CoreGraphics`、`CryptoKit`、`WebKit`、`AppKit`、`SwiftUI`），保证 `Tools/SmokeTest/run-stage*-core.sh` 独立 `swiftc` 编译全绿。
- **ATS 安全边界：** 仅通过 `PiCode/Info.plist` 配置 `NSAllowsLocalNetworking = YES` 与 `NSAllowsArbitraryLoadsInWebContent = YES`，严禁设置全局 `NSAllowsArbitraryLoads = YES`。
- **引擎与反玻璃铁律：** 核心浏览器宿主使用 AppKit `PiWebView: WKWebView`（不采用缺失弹窗/缩放/查找/增量右键菜单的 SwiftUI `WebView`）；网页画布、地址栏与诊断抽屉正文严格保持不透明 `AppTheme.background`，仅悬浮查找条与元素拾取确认浮卡走 `.piGlassSurface(...)` 并支持 Reduce Transparency 实体回退，禁止任何直接 `.glassEffect(` 调用。
- **安全与内存不变量：**
  - `WKScriptMessageHandler` 必须通过 `WeakScriptMessageHandler` 弱引用转发，且 `tearDown()` 必须调用 `removeAllScriptMessageHandlers()`；
  - 网页 JS 仅允许单向遥测上报，绝不暴露宿主写操作/Shell/RPC 接口；
  - 证书放行仅允许 loopback 主机（`localhost` / `127.0.0.1` / `::1`）经用户确认后会话级信任，非 loopback 主机强制 `.performDefaultHandling`。
- **单元测试守卫：** `PiCodeApp.isRunningUnitTests` 为 `true` 时不实例化 `BrowserWindowScene` 活体状态，单测不依赖真实外部网络。
- **双语覆盖：** 全部新增/变更用户可见文案必须在 `PiCode/Localizable.xcstrings` 提供 `en` + `zh-Hans` 译文，通过 `verify-localization.py` 与 `run-localization.sh`。

## Review Focus

- **零重载 Reparenting（Inspector ↔ Pop-out Window ↔ 其他 Inspector Tab）：** 切走 Diff/Code 标签再切回浏览器标签、或点击弹出独立窗口 / 收回主窗、或点击红灯关闭独立窗口时，同一个 `PiWebView`（`ObjectIdentifier`）必须始终存活且绝不重复调用 `load`；主窗右栏在弹出期间显示占位卡片，避免两个容器同时争抢同一个 `NSView`（pinned in Task 2, Task 3, Task 4）。
- **焦点感知快捷键零误伤：** 焦点在 `PiWebView` 或地址栏内时，`⌘R` 刷新网页、`⌘L` 聚焦地址栏、`⌘F` 打开页内查找；焦点回到会话或 Composer 后，`⌘R` 立即恢复 Reload Sessions、`⌘L` 立即恢复 Focus Composer / Stage 4 智能批注（pinned in Task 3）。
- **四场景路由隔离（`main` / `settings` / `sidecar` / `browser`）：** `AppSceneRouter.findMainWindow()` 必须严格排除 `SettingsWindowScene.id`、`SidecarWindowScene.id` 与 `BrowserWindowScene.id`，避免关闭主窗后 MenuBar/全局热键误把独立浏览器窗当成主窗（pinned in Task 4）。
- **安全边界（ATS + Loopback 证书 + Scheme 白名单 + 弱引用释放）：** 非 loopback 域名绝不放行无效证书；`javascript:`/`file:` scheme 拦截；`WeakScriptMessageHandler` 释放后无循环引用；Bridge 解析对超长文本/畸形 payload 严格截断防御（pinned in Task 1, Task 2）。
- **编程式截图附件注入与 Undo 完整性：** 无论目标是 Main Chat 还是 Sidecar Chat，点击“截图发给 AI”或“元素 + 局部截图发给 AI”均不自动发送，精准注入目标 Composer 并可通过 Toast 的 `Undo` 干净撤回图片与文本（pinned in Task 6）。

---

## File Structure

- **Create:**
  - `PiCode/Info.plist` — 极简 ATS 配置（仅 `NSAllowsLocalNetworking` + `NSAllowsArbitraryLoadsInWebContent`，配合 `GENERATE_INFOPLIST_FILE = YES` 合并）
  - `PiCode/Models/BrowserModels.swift` — 零依赖浏览器核心模型、路由策略、确定性 UUIDv5、视口缩放计算、URL 规范化、终端本地端口嗅探器、诊断/元素模型、Bridge 消息安全解析器与 Markdown 格式化器
  - `PiCode/Features/Browser/BrowserScripts.swift` — Page-world 轻量遥测脚本与 Isolated-world（`pie.inspector`）Element Picker / 框架源码线索探针脚本
  - `PiCode/Features/Browser/PiWebView.swift` — `PiWebView: WKWebView`、`WeakScriptMessageHandler`、增量右键菜单（保留原生 + 追加 Pie 动作）、`WKNavigationDelegate`（Loopback 自签名证书确认）与 `WKUIDelegate`（`window.open` / 文件选择 / JS 弹窗）
  - `PiCode/Features/Browser/BrowserSessionManager.swift` — 保活式多标签管理器（含 `BrowserAutomationHost` Phase 3 预留协议、`migrate(from:to:)`、`stopAll()`、每项目最近 URL 持久化）
  - `PiCode/Features/Browser/BrowserWebViewHost.swift` — 零重载 `NSViewRepresentable` 容器（支持安全 reparenting）
  - `PiCode/Features/Browser/BrowserShortcutMonitor.swift` — 焦点感知局部快捷键监视器（`⌘R`/`⇧⌘R`/`⌘L`/`⌘F`/`⌘[`/`⌘]`/`⌘+`/`⌘-`/`⌘0`/`⇧⌘C`）
  - `PiCode/Features/Browser/BrowserTabView.swift` — 浏览器标签主视图（地址栏、进度条、视口/缩放菜单、悬浮液态玻璃查找条、空白起始页与错误态）
  - `PiCode/Features/Browser/BrowserWindowView.swift` — 单实例独立伴随窗口视图（`BrowserWindowScene`、Always-on-Top、标签切换、Dock Back、红灯关闭自动收回）
  - `PiCode/Features/Browser/BrowserDiagnosticsDrawer.swift` — 底部可折叠 Console / Network 诊断抽屉（搜索过滤、单条/批量发送 Main & Sidecar）
  - `PiCode/Features/Browser/BrowserElementPickerBar.swift` — 元素拾取后底部 `.piGlassSurface` 确认浮卡（支持携带局部截图发 Main / Sidecar / 加入批注池）
  - `Tools/SmokeTest/Stage5CoreTest.swift` & `Tools/SmokeTest/run-stage5-core.sh` — 阶段 5 零依赖核心测试 + 8 条源码级静态架构守卫
  - `PiCodeTests/Stage5Tests.swift` — 宿主 XCTest（四场景路由、零重载弹出/收回、附件注入与 Undo、链接分流、宽度协商、批注跳转）
- **Modify:**
  - `PiCode.xcodeproj/project.pbxproj` — 为主 target 的 Debug/Release 配置添加 `INFOPLIST_FILE = PiCode/Info.plist`（保留 `GENERATE_INFOPLIST_FILE = YES`）
  - `PiCode/Models/InspectorWorkspace.swift` — `InspectorTab` 新增 `.browser(id: UUID)`
  - `PiCode/Models/ReviewAnnotation.swift` — `AnnotationSource` 新增 `.browser(tabID: UUID, url: String, title: String?, selector: String?)` 及 `ReviewAnnotationFormatter` 支持
  - `PiCode/Services/PreferencesStore.swift` — 新增 4 项浏览器偏好（`browserLinkRoutingPolicy`、`browserDefaultProfileMode`、`browserAlwaysOnTop`、`detectTerminalDevServerURLs`）
  - `PiCode/App/AppSceneRouter.swift` — 新增 `BrowserWindowScene`、`openBrowserWindow()`、`closeBrowserWindow()`、`findBrowserWindow()`，并在 `findMainWindow()` 中排除它
  - `PiCode/App/PaletteCommand.swift` — 新增 `toggleBrowser`（`⌥⌘B`）与 `newBrowserTab`
  - `PiCode/App/AppState.swift` — 挂载 `browserSessions`、`poppedOutBrowserTabID`、`isBrowserAlwaysOnTop`、浏览器动态宽度协商、会话迁移/清理钩子、`openWebURL(_:forceBuiltIn:)`、Phase 2 截图/元素/诊断/批注路由与 `jumpToAnnotation` 适配
  - `PiCode/PiCodeApp.swift` — 注册单实例 `BrowserWindowScene`、菜单命令 `⌥⌘B`、`applicationWillTerminate` 调用 `state?.browserSessions.stopAll()`
  - `PiCode/Features/Root/RootView.swift` — 工具栏加入 Browser 开关按钮（`⌥⌘B`）、泛化 `InspectorWidthSync` 动态支持浏览器宽度上限、注入 `\.piCodeOpenWebURL` 环境回调与 `PaletteCommand` 派发
  - `PiCode/Features/Inspector/InspectorView.swift` — 渲染 `.browser(id:)` 标签与占位态、标签栏尾部 `+` 新建浏览器标签按钮与右键菜单
  - `PiCode/Features/Conversation/MarkdownView.swift` — 新增 `@Environment(\.piCodeOpenWebURL)` 并在 `PiCodeLinkHandler` 中路由 http(s) 链接
  - `PiCode/Features/Sidecar/SidecarChatView.swift` — 为 Sidecar 对话同样注入 `\.piCodeOpenWebURL`
  - `PiCode/Features/Session/TerminalSessionManager.swift` & `PiCode/Features/Session/TerminalPanel.swift` — `PiTerminalView` 覆写 `requestOpenLink` 与 `dataReceived(slice:)`，终端顶栏展示嗅探到的本地预览芯片
  - `PiCode/Features/Session/PiSessionController.swift` & `PiCode/Features/Composer/ComposerView.swift` — 补齐编程式 `injectComposerAttachment(_:)`（含 Undo）及 `bash` 工具输出的本地 Dev Server URL 嗅探
  - `PiCode/Features/Settings/SettingsView.swift` — `General` 页新增 **Browser** 设置卡片
  - `PiCode/Localizable.xcstrings` — 补齐全部阶段 5 `en` + `zh-Hans` 双语文案

---

### Task 1: Zero-Dependency Core Models, ATS Config & Stage 5 Core Smoke Harness

**Files:**
- Create: `PiCode/Info.plist`
- Modify: `PiCode.xcodeproj/project.pbxproj`
- Create: `PiCode/Models/BrowserModels.swift`
- Modify: `PiCode/Models/InspectorWorkspace.swift`
- Modify: `PiCode/Models/ReviewAnnotation.swift`
- Modify: `PiCode/Services/PreferencesStore.swift`
- Create: `Tools/SmokeTest/Stage5CoreTest.swift`
- Create: `Tools/SmokeTest/run-stage5-core.sh`

**Interfaces:**
- Produces in `PiCode/Models/BrowserModels.swift`:
  - `enum BrowserLinkRoutingPolicy: String, Codable, CaseIterable, Identifiable, Sendable` (`.localDevOnly`, `.allInPanel`, `.alwaysExternal`, `func shouldOpenInBuiltInBrowser(_ url: URL) -> Bool`)
  - `enum BrowserProfileMode: String, Codable, CaseIterable, Identifiable, Sendable` (`.projectIsolated`, `.ephemeral`, `static func projectStoreIdentifier(for projectPath: String) -> UUID`)
  - `enum BrowserViewportPreset: String, CaseIterable, Identifiable, Sendable` (`.responsive`, `.desktop1280`, `.tablet768`, `.mobile390`, `var logicalWidth: CGFloat?`, `func recommendedZoom(forAvailableWidth: CGFloat) -> CGFloat`)
  - `enum BrowserURLNormalizer` (`normalizeUserInput(_ raw: String) -> URL?`, `isAllowedScheme(_ scheme: String?) -> Bool`, `isLocalDevelopmentURL(_ url: URL) -> Bool`, `isLoopbackHost(_ host: String?) -> Bool`)
  - `enum LocalDevURLDetector` (`stripANSIEscapes(_ raw: String) -> String`, `extractURLs(from rawText: String) -> [URL]`, `merge(_ detected: [URL], into existing: [URL], limit: Int = 6) -> [URL]`)
  - `struct BrowserConsoleEntry`, `struct BrowserNetworkEntry`, `struct BrowserPickedElement`, `enum BrowserBridgeEvent`, `enum BrowserBridgeMessageParser` (`parse(_ raw: Any) -> BrowserBridgeEvent?`)
  - `enum BrowserContextFormatter` (`formatElement(_:)`, `formatConsoleEntries(_:)`, `formatNetworkEntries(_:)`)
- Modifies:
  - `InspectorTab.browser(id: UUID)`（`isPinned == false`）
  - `AnnotationSource.browser(tabID: UUID, url: String, title: String?, selector: String?)`
  - `PreferencesStore`: `browserLinkRoutingPolicy`（default `.localDevOnly`）、`browserDefaultProfileMode`（default `.projectIsolated`）、`browserAlwaysOnTop`（default `false`）、`detectTerminalDevServerURLs`（default `true`）

- [ ] **Step 1: Write the failing Stage 5 core test (`Stage5CoreTest.swift` & `run-stage5-core.sh`)**

Create `Tools/SmokeTest/Stage5CoreTest.swift` covering:
1. `BrowserURLNormalizer`:
   - `":5173"` → `http://localhost:5173`, `":3000/app?x=1"` → `http://localhost:3000/app?x=1`
   - `"localhost:8080"` → `http://localhost:8080`, `"127.0.0.1:4000"` → `http://127.0.0.1:4000`, `"[::1]:3000"` → `http://[::1]:3000`
   - `"example.com/docs"` → `https://example.com/docs`, `"about:blank"` → `about:blank`
   - Rejects `"javascript:alert(1)"`, `"file:///etc/passwd"`, `"data:text/html,hi"`, empty/whitespace strings.
   - `isLocalDevelopmentURL` returns `true` for `localhost`, `foo.localhost`, `127.0.0.1`, `::1`, `my-mac.local`, and `false` for `https://apple.com`.
   - `isLoopbackHost` returns `true` ONLY for `localhost`, `127.0.0.1`, `::1` (returns `false` for `192.168.1.10`, `evil.com`, `localhost.evil.com`).
2. `BrowserLinkRoutingPolicy`:
   - `.localDevOnly` routes `http://localhost:5173` → `true`, `https://github.com` → `false`.
   - `.allInPanel` routes both `http://localhost:5173` and `https://github.com` → `true`, rejects `mailto:`.
   - `.alwaysExternal` routes all → `false`.
3. `BrowserProfileMode.projectStoreIdentifier(for:)`:
   - Same path (with/without trailing slash or tilde normalization) produces identical UUID; different paths produce distinct UUIDs; RFC 4122 version nibble == `5` and variant bits == `0b10`.
4. `LocalDevURLDetector`:
   - Extracts Vite ANSI-colored `"\u{001B}[32m➜\u{001B}[0m  Local:   \u{001B}[36mhttp://localhost:5173/\u{001B}[0m"` → `["http://localhost:5173/"]`.
   - Normalizes `http://0.0.0.0:8000/api` → `http://localhost:8000/api`.
   - Strips trailing punctuation (`"Running at http://127.0.0.1:3000."` → `http://127.0.0.1:3000`).
   - Deduplicates by `(scheme, host, port)` and caps to `limit: 6` with newest first.
5. `BrowserBridgeMessageParser` & `BrowserContextFormatter`:
   - Parses console/network/picked-element dictionaries cleanly; truncates oversized `message` (> 4000 chars) and `outerHTMLSnippet` (> 1500 chars); returns `nil` on malformed payloads.
   - Formats picked element with `frameworkHint`, selector, styles, and HTML snippet into fenced Markdown.
6. `InspectorWorkspace` & `ReviewAnnotation`:
   - Opening/closing `.browser(id:)` dynamic tabs preserves pinned tabs and falls back to neighbor/`lastPinnedTab`.
   - `ReviewAnnotation(source: .browser(...))` formats cleanly via `ReviewAnnotationFormatter.format(_:)` and `formatDirectQuote(_:)`.
7. `PreferencesStore(defaults:)`:
   - Verifies defaults and round-trip `persist()` for all 4 new browser preferences.

Create executable `Tools/SmokeTest/run-stage5-core.sh` mirroring `run-stage4-core.sh`.

- [ ] **Step 2: Run `run-stage5-core.sh` to verify failure before implementation**

Run: `chmod +x Tools/SmokeTest/run-stage5-core.sh && ./Tools/SmokeTest/run-stage5-core.sh`
Expected: FAIL compilation (missing `BrowserURLNormalizer` / `BrowserModels` symbols).

- [ ] **Step 3: Implement `BrowserModels.swift`, update `InspectorWorkspace.swift`, `ReviewAnnotation.swift`, `PreferencesStore.swift`, and add `PiCode/Info.plist`**

- Implement `PiCode/Models/BrowserModels.swift` with zero third-party imports (`Foundation`, `CoreGraphics`, `CryptoKit` only). Use `CryptoKit.Insecure.SHA1` for RFC 4122 UUIDv5 derivation so zero custom crypto code is required.
- Extend `InspectorTab` in `PiCode/Models/InspectorWorkspace.swift` with `case browser(id: UUID)` (updating exhaustive `switch`es in `InspectorView.swift` with a temporary placeholder branch until Task 3, or keeping compile clean across targets).
- Extend `AnnotationSource` in `PiCode/Models/ReviewAnnotation.swift` with `case browser(tabID: UUID, url: String, title: String?, selector: String?)`, updating `compactBadgeText`, `displayTitle`, and `ReviewAnnotationFormatter`.
- Add the 4 browser preferences to `PiCode/Services/PreferencesStore.swift` (properties, `init(defaults:)`, `persist()`, `Keys`).
- Create `PiCode/Info.plist` containing ONLY `NSAppTransportSecurity` (`NSAllowsLocalNetworking = true`, `NSAllowsArbitraryLoadsInWebContent = true`), and wire `INFOPLIST_FILE = PiCode/Info.plist;` into both Debug and Release configurations of the `PiCode` app target in `PiCode.xcodeproj/project.pbxproj` while keeping `GENERATE_INFOPLIST_FILE = YES;`.

- [ ] **Step 4: Run Stage 5 & prior Stage core tests + Debug build**

Run:
- `./Tools/SmokeTest/run-stage5-core.sh` → Expected: ALL PASS
- `./Tools/SmokeTest/run-stage4-core.sh` → Expected: ALL PASS
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation build` → Expected: `BUILD SUCCEEDED`

- [ ] **Step 5: Commit Task 1**

```bash
git add PiCode/Info.plist PiCode.xcodeproj/project.pbxproj PiCode/Models/BrowserModels.swift PiCode/Models/InspectorWorkspace.swift PiCode/Models/ReviewAnnotation.swift PiCode/Services/PreferencesStore.swift Tools/SmokeTest/Stage5CoreTest.swift Tools/SmokeTest/run-stage5-core.sh
git commit -m "feat: add Stage 5 core browser models, ATS config, and smoke test harness"
```

---

### Task 2: Keep-Alive `PiWebView`, Dual-World JS Bridge, `BrowserSessionManager` & Zero-Reload Host

**Files:**
- Create: `PiCode/Features/Browser/BrowserScripts.swift`
- Create: `PiCode/Features/Browser/PiWebView.swift`
- Create: `PiCode/Features/Browser/BrowserSessionManager.swift`
- Create: `PiCode/Features/Browser/BrowserWebViewHost.swift`

**Interfaces:**
- Produces:
  - `enum BrowserScripts`:
    - `static let telemetryWorld: WKContentWorld = .page`
    - `static let inspectorWorld: WKContentWorld = .world(name: "pie.inspector")`
    - `static let telemetryHandlerName = "pieTelemetry"`
    - `static let inspectorHandlerName = "pieInspector"`
    - `static var telemetryUserScript: WKUserScript`（`atDocumentStart`, `.page`）
    - `static var elementPickerStartJS: String`、`static var elementPickerStopJS: String`
    - `static var frameworkHintLookupJS: String`（page-world 只读探针，按临时 `data-pie-pick-id` 读取 React Fiber / Vue `__file` / `data-insp-path` 后立即移除该属性）
    - `static var currentSelectionJS: String`（读取当前网页 `window.getSelection()?.toString()` 与选区 rect）
  - `final class PiWebView: WKWebView`（`isInspectable = true`、`allowsBackForwardNavigationGestures = true`、`applyTheme(colorScheme:)`、增量 `willOpenMenu(_:with:)` 回调）
  - `@MainActor protocol BrowserAutomationHost: AnyObject`（Phase 3 预留接缝）
  - `@Observable @MainActor final class ManagedBrowserTab: Identifiable`（`load(_:)`, `reload(fromOrigin:)`, `goBack()`, `goForward()`, `stopLoading()`, `setPageZoom(_:)`, `setViewportPreset(_:)`, `setElementPickerActive(_:)`, `find(_:backwards:)`, `clearFind()`, `captureSnapshotPNG(clipRect:) async throws -> Data`, `clearSiteData() async`, `clearDiagnostics()`, `tearDown()`）
  - `@Observable @MainActor final class BrowserSessionManager: BrowserAutomationHost`（`createTab(...)`, `tab(id:)`, `tabs(forSessionKey:)`, `migrate(from:to:)`, `closeTab(id:)`, `closeTabs(forSessionKey:)`, `stopAll()`, `recordDetectedDevURL(_:forSessionKey:)`, `detectedDevURLs(forSessionKey:)`, `recentURLs(forProjectPath:)`）
  - `struct BrowserWebViewHost: NSViewRepresentable`（安全 reparenting 容器）

- [ ] **Step 1: Implement `BrowserScripts.swift`**

- Write `telemetryUserScript`: idempotent guard, safe circular-reference serializer for `console.log/info/warn/error`, `window.onerror`, `unhandledrejection`, non-invasive `fetch` & `XMLHttpRequest` wrappers (never calling `response.text()` or consuming streams), and 50ms micro-batching to `window.webkit.messageHandlers.pieTelemetry.postMessage(...)`.
- Write `elementPickerStartJS` / `elementPickerStopJS` targeting `.world(name: "pie.inspector")`: mounts a `pointer-events: none` closed Shadow DOM overlay + dimension badge; tracks `mousemove` highlight, `keydown(Escape)` cancel, and `click` capture (preventing default navigation, tagging temporary `data-pie-pick-id`, sending `BrowserPickedElement` payload to `pieInspector`).
- Write `frameworkHintLookupJS`: minimal page-world read-only helper locating `[data-pie-pick-id="<token>"]`, removing the attribute immediately, and inspecting React Fiber (`__reactFiber$` → `_debugSource` + component name), Vue 3 (`__vueParentComponent?.type?.__file`), or `data-insp-path` / `data-source-loc`.

- [ ] **Step 2: Implement `PiWebView.swift`**

- Implement `WeakScriptMessageHandler` so `WKUserContentController` never retains `ManagedBrowserTab`.
- Subclass `WKWebView` as `PiWebView`:
  - `isInspectable = true`, `allowsBackForwardNavigationGestures = true`;
  - `applyTheme(colorScheme:)`: sets `underPageBackgroundColor` to `#171717` (dark) / `#FFFFFF` (light), matching `AppTheme.background`;
  - Override `willOpenMenu(_ menu: NSMenu, with event: NSEvent)`: preserve all native WebKit items (including Inspect Element) and prepend a clean Pie section (`Annotate Selection…` / `Ask Sidecar` / `Quote in Main Chat` when `cachedHasSelection` is true, plus `Pick Element for AI`, `Send Screenshot to Main`, `Send Screenshot to Sidecar`, `Open in Default Browser`).
- Implement `WKNavigationDelegate` & `WKUIDelegate` bridge:
  - Enforce `BrowserURLNormalizer.isAllowedScheme` in `decidePolicyFor navigationAction`;
  - Set `preferences.preferredHTTPSNavigationPolicy = .keepAsRequested` (preventing unwanted HTTPS upgrades on local HTTP dev servers);
  - Handle `didReceive challenge` strictly for `BrowserURLNormalizer.isLoopbackHost(host)` with native confirmation alert + in-memory `trustedLoopbackHosts` set; non-loopback hosts always fall through to `.performDefaultHandling`;
  - Handle `createWebViewWithConfiguration` by delegating to `BrowserSessionManager` to open a new `.browser(id:)` tab in the same session using the supplied `WKWebViewConfiguration` (preserving `window.opener` for OAuth popups) and closing it on `webViewDidClose(_:)`;
  - Implement native JS alert/confirm/prompt dialogs (`NSAlert`) and `<input type="file">` (`NSOpenPanel`).

- [ ] **Step 3: Implement `BrowserSessionManager.swift` & `BrowserWebViewHost.swift`**

- Build `ManagedBrowserTab` with KVO observation on `url`, `title`, `isLoading`, `estimatedProgress`, `canGoBack`, `canGoForward`, `hasOnlySecureContent` (properly cleaned up in `tearDown()`), ring buffers (`consoleLogs` cap 500, `networkEntries` cap 300), and `captureSnapshotPNG(clipRect:)` using `WKSnapshotConfiguration` (capping `snapshotWidth` to `1440` for token efficiency and converting `NSImage` to PNG `Data`).
- Build `BrowserSessionManager` conforming to `BrowserAutomationHost`, with per-project `WKWebsiteDataStore(forIdentifier:)` (via `BrowserProfileMode.projectStoreIdentifier`), `migrate(from:to:)`, `stopAll()`, and lightweight JSON persistence of per-project recent URLs (`<Application Support>/PiCode/browser-history.json`, injectable URL for tests).
- Build `BrowserWebViewHost` (`NSViewRepresentable`) that reparents `tab.webView` into `BrowserContainerNSView` without reloading, and in `dismantleNSView` detaches ONLY if `tab.webView.superview === nsView`.

- [ ] **Step 4: Build to verify zero Swift 6 concurrency warnings/errors**

Run: `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation build`
Expected: `BUILD SUCCEEDED`

- [ ] **Step 5: Commit Task 2**

```bash
git add PiCode/Features/Browser/BrowserScripts.swift PiCode/Features/Browser/PiWebView.swift PiCode/Features/Browser/BrowserSessionManager.swift PiCode/Features/Browser/BrowserWebViewHost.swift
git commit -m "feat: add keep-alive PiWebView, dual-world JS bridge, and BrowserSessionManager"
```

---

### Task 3: Inspector Browser Tab UI, Viewport Controls, Focus-Scoped Shortcuts & Width Negotiation

**Files:**
- Create: `PiCode/Features/Browser/BrowserShortcutMonitor.swift`
- Create: `PiCode/Features/Browser/BrowserTabView.swift`
- Modify: `PiCode/App/PaletteCommand.swift`
- Modify: `PiCode/App/AppState.swift`
- Modify: `PiCode/Features/Root/RootView.swift`
- Modify: `PiCode/Features/Inspector/InspectorView.swift`
- Modify: `PiCode/PiCodeApp.swift`

**Interfaces:**
- Produces:
  - `BrowserTabView(tab: ManagedBrowserTab, state: AppState, isPoppedOutWindow: Bool)`
  - `BrowserEmptyStartView(tab: ManagedBrowserTab, state: AppState)`
  - `BrowserShortcutMonitor`（焦点在 `PiWebView` 或地址栏/查找栏时拦截 `⌘R`/`⇧⌘R`/`⌘L`/`⌘F`/`⌘[`/`⌘]`/`⌘+`/`⌘-`/`⌘0`/`⇧⌘C`）
  - `PaletteCommand.toggleBrowser`（`⌥⌘B`）、`PaletteCommand.newBrowserTab`
  - `AppState`: `let browserSessions = BrowserSessionManager()`, `openBrowserTab(url:profileMode:activate:)`, `toggleBrowser()`, `maxInspectorWidth(windowWidth:sidebarVisible:sidebarWidth:isBrowserActive:)`, `requestBrowserInspectorRoom()`

- [ ] **Step 1: Implement `BrowserShortcutMonitor.swift` and `BrowserTabView.swift`**

- `BrowserShortcutMonitor`: uses `NSEvent.addLocalMonitorForEvents(matching: .keyDown)` scoped to the owning window, verifying `window.firstResponder` is a descendant of the browser subtree before intercepting `⌘R` / `⇧⌘R` / `⌘L` / `⌘F` / `⌘[` / `⌘]` / `⌘+` / `⌘-` / `⌘0` / `⇧⌘C` so unrelated surfaces keep their global bindings (`⌘R` Reload Sessions, `⌘L` Focus Composer / Annotate).
- `BrowserTabView`:
  - Compact top chrome (`36pt`, opaque `AppTheme.background` + `0.5pt` bottom border): Back/Forward/Reload-or-Stop, security lock icon, focusable editable address field (`⌘L` selects all; Enter runs `BrowserURLNormalizer.normalizeUserInput`), `2pt` loading progress bar overlay, Viewport/Zoom menu (`Responsive` / `Desktop 1280` / `Tablet 768` / `Mobile 390` + zoom controls + `Clear Site Data` + `Switch to Ephemeral Tab`), Element Picker toggle (`magic-wand-01`, `⇧⌘C`), Screenshot menu (`image-01`: Send to Main / Ask Sidecar / Copy PNG), Diagnostics Drawer toggle (`terminal` + error count badge), Pop Out / Dock Back button (`arrow-up-right-01`), Open in Default Browser button.
  - Main canvas: renders `BrowserEmptyStartView` when `tab.currentURL == nil` (showing detected dev server chips, quick `:3000`/`:5173` hints, and recent project URLs); renders load error view with Retry / Open External / Ask Sidecar when provisional load fails; otherwise renders `BrowserWebViewHost(tab: tab)` respecting `viewportPreset` centering & `recommendedZoom(forAvailableWidth:)`.
  - Floating Find Bar (when `tab.isFindBarVisible`): top-trailing `.piGlassSurface(in: RoundedRectangle(cornerRadius: 12), interactive: true, fallbackFill: AppTheme.elevated, fallbackStroke: AppTheme.cardStroke)` with search field, Previous/Next buttons, `Esc` dismiss.

- [ ] **Step 2: Wire `InspectorView.swift`, `AppState.swift`, `RootView.swift`, `PaletteCommand.swift`, and `PiCodeApp.swift`**

- In `PaletteCommand.swift`: add `.toggleBrowser` (`"Toggle Browser"`, shortcut `"⌥⌘B"`, icon `"globe"`, group `.view`) and `.newBrowserTab` (`"New Browser Tab"`, icon `"globe"`, group `.view`).
- In `AppState.swift`:
  - Mount `let browserSessions = BrowserSessionManager()`;
  - Hook `browserSessions.migrate(from: oldKey, to: newKey)` alongside every `terminalSessions.migrate(...)` call, and `browserSessions.closeTabs(forSessionKey:)` on session deletion;
  - Add `openBrowserTab(url: URL? = nil, profileMode: BrowserProfileMode? = nil)` and `toggleBrowser()`;
  - Update `maxInspectorWidth(...)` and add `requestBrowserInspectorRoom()` so active `.browser` tabs can widen smoothly beyond `720pt` up to `min(1400, windowWidth - sidebarAllowance - minCenterColumnWidth)`;
  - Update `performCloseInspectorTab(_:in:)` so closing a `.browser(let id)` tab calls `browserSessions.closeTab(id: id)` (and closes the standalone window if it was popped out).
- In `RootView.swift`:
  - Add Browser toolbar toggle button (`globe`, `⌥⌘B`) in the trailing semantic capsule alongside Sidecar, Notifications, and Inspector;
  - Generalize `InspectorSplitWidthSync` into `InspectorWidthSync(revision:targetWidth:)` handling both Split Diff (`560pt`) and Browser (`560pt`), and feed dynamic `max` to `.inspectorColumnWidth(min:ideal:max:)`;
  - Dispatch `.toggleBrowser` and `.newBrowserTab` in `perform(_:)`.
- In `InspectorView.swift`:
  - Render `.browser(let id)` in `tabContent` (showing `BrowserTabView` when docked, or a clean "Showing in standalone Browser window" placeholder with `Bring Back Here` & `Focus Window` when `state.poppedOutBrowserTabID == id`);
  - Display live title/host, loading indicator, error badge, and context menu (`Pop Out to Window`, `Duplicate Tab`, `Copy URL`, `Open in Default Browser`, `Close`, `Close Others`) on `.browser` chips;
  - Add a compact `+` / `globe` new-browser-tab button at the trailing edge of `InspectorTabBar`.
- In `PiCodeApp.swift`:
  - Call `state?.browserSessions.stopAll()` in `applicationWillTerminate`;
  - Add `Toggle Browser` (`⌥⌘B`) in `CommandGroup(after: .sidebar)`.

- [ ] **Step 3: Verify build & core tests**

Run:
- `./Tools/SmokeTest/run-stage5-core.sh` → Expected: ALL PASS
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation build` → Expected: `BUILD SUCCEEDED`

- [ ] **Step 4: Commit Task 3**

```bash
git add PiCode/Features/Browser/BrowserShortcutMonitor.swift PiCode/Features/Browser/BrowserTabView.swift PiCode/App/PaletteCommand.swift PiCode/App/AppState.swift PiCode/Features/Root/RootView.swift PiCode/Features/Inspector/InspectorView.swift PiCode/PiCodeApp.swift
git commit -m "feat: integrate Browser dynamic Inspector tab, address bar, shortcuts, and width sync"
```

---

### Task 4: Standalone Companion Window (`BrowserWindowScene`) & Zero-Reload Pop-Out / Dock Back

**Files:**
- Modify: `PiCode/App/AppSceneRouter.swift`
- Create: `PiCode/Features/Browser/BrowserWindowView.swift`
- Modify: `PiCode/App/AppState.swift`
- Modify: `PiCode/PiCodeApp.swift`

**Interfaces:**
- Produces:
  - `enum BrowserWindowScene { static let id = "browser" }`
  - `AppSceneRouter`: `isBrowserWindowVisible`, `openBrowserWindow()`, `closeBrowserWindow()`, `findBrowserWindow()`, updated `findMainWindow()` excluding `BrowserWindowScene.id`
  - `AppState`: `var poppedOutBrowserTabID: UUID?`, `var isBrowserAlwaysOnTop: Bool`, `popOutBrowserTab(_ id: UUID)`, `dockBackBrowserTab()`, `handleBrowserWindowDidClose()`
  - `BrowserWindowView(state: AppState)`

- [ ] **Step 1: Extend `AppSceneRouter.swift` with `BrowserWindowScene`**

- Add `enum BrowserWindowScene { static let id = "browser" }`.
- Implement `isBrowserWindowVisible`, `openBrowserWindow()`, `closeBrowserWindow()`, `findBrowserWindow()` mirroring `SidecarWindowScene`.
- Exclude `window.identifier?.rawValue != BrowserWindowScene.id` inside `findMainWindow()`.

- [ ] **Step 2: Implement `BrowserWindowView.swift` and wire `PiCodeApp.swift` & `AppState.swift`**

- `BrowserWindowView`:
  - Renders a compact top tab strip listing all `.browser` tabs of the active session (plus `+` button), Pin Always-on-Top toggle, and `Dock Back` button (`收回主窗`);
  - Hosts `BrowserTabView(tab: activeTab, state: state, isPoppedOutWindow: true)` for the popped-out tab — reparenting the exact same `tab.webView` with zero reload;
  - Uses a `BrowserWindowConfigurator` `NSViewRepresentable` (same pattern as `SidecarWindowConfigurator`) to apply `window.level = isAlwaysOnTop ? .floating : .normal` and observe `NSWindow.willCloseNotification` → `state.handleBrowserWindowDidClose()` (clears `poppedOutBrowserTabID` so the tab docks back cleanly without destroying `WKWebView` state).
- Register single-instance `Window("Browser", id: BrowserWindowScene.id)` inside `PiCodeApp.body` guarded by `if let state`.
- Implement `popOutBrowserTab(_ id: UUID)`, `dockBackBrowserTab()`, and `handleBrowserWindowDidClose()` in `AppState.swift`.

- [ ] **Step 3: Build & verify clean compilation**

Run: `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation build`
Expected: `BUILD SUCCEEDED`

- [ ] **Step 4: Commit Task 4**

```bash
git add PiCode/App/AppSceneRouter.swift PiCode/Features/Browser/BrowserWindowView.swift PiCode/App/AppState.swift PiCode/PiCodeApp.swift
git commit -m "feat: add standalone BrowserWindowScene with zero-reload pop-out and dock-back"
```

---

### Task 5: Smart Link Routing (Markdown + Terminal) & Local Dev Server Port Sniffing

**Files:**
- Modify: `PiCode/App/AppState.swift`
- Modify: `PiCode/Features/Conversation/MarkdownView.swift`
- Modify: `PiCode/Features/Root/RootView.swift`
- Modify: `PiCode/Features/Sidecar/SidecarChatView.swift`
- Modify: `PiCode/Features/Session/TerminalSessionManager.swift`
- Modify: `PiCode/Features/Session/TerminalPanel.swift`
- Modify: `PiCode/Features/Session/PiSessionController.swift`

**Interfaces:**
- Produces:
  - `EnvironmentValues.piCodeOpenWebURL: ((URL) -> Void)?`
  - `AppState.openWebURL(_ url: URL, forceBuiltIn: Bool = false)`
  - `PiTerminalView.onOpenLink: ((URL) -> Void)?` & `onDetectedLocalURLs: (([URL]) -> Void)?`

- [ ] **Step 1: Wire `openWebURL` routing in `AppState`, `MarkdownView`, `RootView`, and `SidecarChatView`**

- Add `AppState.openWebURL(_ url: URL, forceBuiltIn: Bool = false)`:
  - Validates `BrowserURLNormalizer.isAllowedScheme(url.scheme)`;
  - Evaluates `forceBuiltIn || preferences.browserLinkRoutingPolicy.shouldOpenInBuiltInBrowser(url)`:
    - If `true`: reuses an empty `.browser` tab (or existing tab already matching the same URL) or creates a new `.browser(id:)` tab in the active session and navigates;
    - If `false`: delegates to `WorkspaceLauncher.openWebURL(url.absoluteString)`.
- Add `@Entry var piCodeOpenWebURL: ((URL) -> Void)? = nil` in `MarkdownView.swift` and route non-`picode://` links in `PiCodeLinkHandler` through `openWebURL?(url) ?? WorkspaceLauncher.openWebURL(url.absoluteString)`.
- Inject `.environment(\.piCodeOpenWebURL) { url in state.openWebURL(url) }` on `RootView` and `SidecarChatView`.

- [ ] **Step 2: Wire `PiTerminalView` link click & live PTY/bash local dev URL detection**

- In `TerminalSessionManager.swift` (`PiTerminalView`):
  - Override `open func requestOpenLink(source: TerminalView, link: String, params: [String: String])`: if `URL(string: link)` is http(s), invoke `onOpenLink?(url)` instead of unconditionally calling `NSWorkspace.shared.open`; otherwise fall back to `super.requestOpenLink(...)`;
  - Override `open func dataReceived(slice: ArraySlice<UInt8>)`: call `super.dataReceived(slice: slice)` first, then append UTF-8 bytes into a bounded 4 KiB sliding tail buffer (throttled ~250ms) and feed `LocalDevURLDetector.extractURLs(from:)` to notify `ManagedPTYSession.onDetectedLocalURLs`.
- Wire `TerminalSessionManager` callbacks in `AppState` → `browserSessions.recordDetectedDevURL(url, forSessionKey: sessionKey)` (guarded by `preferences.detectTerminalDevServerURLs`).
- In `PiSessionController.swift`: when a `bash` tool item updates/finishes with text output, scan via `LocalDevURLDetector.extractURLs(from:)` and invoke an `onDetectedLocalURLs` callback wired by `AppState`.
- In `TerminalPanel.swift`: when `preferences.detectTerminalDevServerURLs` is true and `state.browserSessions.detectedDevURLs(forSessionKey: sessionKey)` is non-empty, show a compact preview chip (`globe` + `host:port`, or a dropdown menu when multiple ports are active) in `topBar` that calls `state.openWebURL(url, forceBuiltIn: true)`.

- [ ] **Step 3: Build & smoke test**

Run:
- `./Tools/SmokeTest/run-stage5-core.sh` → Expected: ALL PASS
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation build` → Expected: `BUILD SUCCEEDED`

- [ ] **Step 4: Commit Task 5**

```bash
git add PiCode/App/AppState.swift PiCode/Features/Conversation/MarkdownView.swift PiCode/Features/Root/RootView.swift PiCode/Features/Sidecar/SidecarChatView.swift PiCode/Features/Session/TerminalSessionManager.swift PiCode/Features/Session/TerminalPanel.swift PiCode/Features/Session/PiSessionController.swift
git commit -m "feat: add smart local link routing and terminal dev-server URL sniffing"
```

---

### Task 6: Phase 2 Diagnostics Drawer, Element Picker & Screenshot / Annotation Loop to Main & Sidecar

**Files:**
- Modify: `PiCode/Features/Session/PiSessionController.swift`
- Modify: `PiCode/Features/Composer/ComposerView.swift`
- Create: `PiCode/Features/Browser/BrowserDiagnosticsDrawer.swift`
- Create: `PiCode/Features/Browser/BrowserElementPickerBar.swift`
- Modify: `PiCode/Features/Browser/BrowserTabView.swift`
- Modify: `PiCode/App/AppState.swift`

**Interfaces:**
- Produces:
  - `PiSessionController.injectComposerAttachment(_ attachment: Attachment) -> (() -> Void)`
  - `BrowserDiagnosticsDrawer(tab: ManagedBrowserTab, state: AppState)`
  - `BrowserElementPickerBar(element: BrowserPickedElement, tab: ManagedBrowserTab, state: AppState)`
  - `AppState`:
    - `sendBrowserScreenshot(tabID: UUID, clipRect: CGRect?, promptBlock: String?, to target: AnnotationRouteTarget) async`
    - `sendBrowserPickedElement(_ element: BrowserPickedElement, includeScreenshot: Bool, to target: AnnotationRouteTarget) async`
    - `addBrowserElementToAnnotations(_ element: BrowserPickedElement, note: String)`
    - `sendBrowserDiagnostics(tabID: UUID, markdown: String, to target: AnnotationRouteTarget) async`
    - `annotateBrowserSelection(tabID: UUID, selectedText: String, screenRect: CGRect, windowNumber: Int)`
    - Updated `jumpToAnnotation(_:)` handling `.browser(tabID:url:title:selector:)`

- [ ] **Step 1: Add programmatic attachment injection with Undo to `PiSessionController` & `ComposerView`**

- In `PiSessionController.swift`: add `pendingInjectedAttachments: [Attachment]`, `pendingRemovedAttachmentIDs: Set<UUID>`, `composerAttachmentSyncTick: Int`, `injectComposerAttachment(_:) -> (() -> Void)`, and `consumeComposerAttachmentMutations() -> (added: [Attachment], removedIDs: Set<UUID>)`.
- In `ComposerView.swift`: observe `.onChange(of: controller.composerAttachmentSyncTick)` to append newly injected attachments and remove undone IDs cleanly, keeping `controller.drafts.setText(text, for: key, attachments: attachments)` in sync. Ensure `.onAppear` also drains any queued attachments (handling the case where Sidecar just opened!).

- [ ] **Step 2: Build `BrowserDiagnosticsDrawer.swift` & `BrowserElementPickerBar.swift`**

- `BrowserDiagnosticsDrawer`:
  - Resizable top drag handle (`120–320pt`), opaque `AppTheme.background`;
  - Segmented switcher `Console` / `Network`, severity filter (`All` / `Errors`), search filter field, `Send Errors to Main`, `Ask Sidecar`, `Clear` buttons;
  - Per-row hover actions: `Send to Main`, `Ask Sidecar`, `Copy`.
- `BrowserElementPickerBar`:
  - Anchored at bottom of `BrowserTabView` canvas via `.piGlassSurface(in: RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: true, fallbackFill: AppTheme.elevated, fallbackStroke: AppTheme.cardStroke)`;
  - Displays `<tag>#id.class`, optional `frameworkHint` badge, toggle `Include screenshot` (default `true`), and buttons `Add to Annotations`, `Ask Sidecar`, `Send to Main`, `Dismiss`.
- Mount both inside `BrowserTabView.swift` and wire `PiWebView` context-menu actions (`Annotate Selection…`, `Ask Sidecar`, `Quote in Main Chat`, `Pick Element for AI`, `Send Screenshot to Main`, `Send Screenshot to Sidecar`).

- [ ] **Step 3: Wire Phase 2 routing actions & `jumpToAnnotation` in `AppState.swift`**

- Implement `sendBrowserScreenshot(...)`: captures PNG via `tab.captureSnapshotPNG(clipRect:)`, creates `Attachment(kind: .image, mimeType: "image/png", ...)`, injects into Main or Sidecar controller (opening/ensuring Sidecar when `.sidecar`), optionally appends `promptBlock` via `appendBlockToComposerDraft(...)`, focuses target Composer, and shows an Undo Toast that reverses BOTH the attachment and text insertion!
- Implement `sendBrowserPickedElement(...)`, `addBrowserElementToAnnotations(...)`, `sendBrowserDiagnostics(...)`, and `annotateBrowserSelection(...)`.
- Update `AppState.jumpToAnnotation(_:)`: on `.browser(let tabID, let url, _, _)`, if `browserSessions.tab(id: tabID)` exists, focus it (either via `sceneRouter.openBrowserWindow()` if popped out, or `openInspectorTab(.browser(id: tabID))`); otherwise open a new browser tab for `URL(string: url)`.

- [ ] **Step 4: Build & verify**

Run: `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation build`
Expected: `BUILD SUCCEEDED`

- [ ] **Step 5: Commit Task 6**

```bash
git add PiCode/Features/Session/PiSessionController.swift PiCode/Features/Composer/ComposerView.swift PiCode/Features/Browser/BrowserDiagnosticsDrawer.swift PiCode/Features/Browser/BrowserElementPickerBar.swift PiCode/Features/Browser/BrowserTabView.swift PiCode/App/AppState.swift
git commit -m "feat: add browser diagnostics drawer, element picker, and screenshot/annotation routing to Main and Sidecar"
```

---

### Task 7: Settings UI, Bilingual Localization, Architectural Guardrails & Full Verification

**Files:**
- Modify: `PiCode/Features/Settings/SettingsView.swift`
- Modify: `PiCode/Localizable.xcstrings`
- Modify: `Tools/SmokeTest/run-stage5-core.sh`
- Create: `PiCodeTests/Stage5Tests.swift`

- [ ] **Step 1: Add Settings → General → Browser section and complete `Localizable.xcstrings`**

- In `PiCode/Features/Settings/SettingsView.swift` (`General` tab): add a `Browser` `SettingsSection` with:
  - Picker: `Open links in built-in browser` (`Local development URLs only` / `All web links` / `Always use default browser`);
  - Picker: `Default browser storage` (`Isolated per project` / `Temporary (ephemeral)`);
  - Toggle: `Detect local dev server URLs in terminal`;
  - Toggle: `Keep popped-out Browser window on top` (synced live to `state.isBrowserAlwaysOnTop`).
- Add complete `en` and `zh-Hans` entries for every new Stage 5 UI string, menu item, tooltip, alert, and toast in `PiCode/Localizable.xcstrings`.

- [ ] **Step 2: Add all 8 static architectural guardrails to `Tools/SmokeTest/run-stage5-core.sh`**

Append guardrail checks verifying:
1. `AppSceneRouter.swift` excludes `SettingsWindowScene.id`, `SidecarWindowScene.id`, and `BrowserWindowScene.id` in `findMainWindow()`;
2. `PiCodeApp.swift` registers `BrowserWindowScene.id` inside the `if let state` test guard;
3. `PiWebView.swift` uses `WeakScriptMessageHandler` and calls `removeAllScriptMessageHandlers()`;
4. `PiWebView.swift` enables `isInspectable = true` and guards TLS trust overrides with `isLoopbackHost`;
5. `BrowserTabView.swift` and `BrowserDiagnosticsDrawer.swift` contain zero direct `.glassEffect(` calls;
6. `PiCode/Info.plist` declares `NSAllowsLocalNetworking` & `NSAllowsArbitraryLoadsInWebContent` and does NOT contain global `<key>NSAllowsArbitraryLoads</key>`;
7. `PiCode/Models/BrowserModels.swift` has zero third-party SPM imports;
8. `BrowserSessionManager.swift` implements `migrate(from:` and `stopAll()`, wired in `AppState.swift` and `PiCodeApp.swift`.

- [ ] **Step 3: Write host XCTest suite (`PiCodeTests/Stage5Tests.swift`)**

Test end-to-end app-level seams without external network calls:
1. `testAppSceneRouterFourScenes`: `main`, `settings`, `sidecar`, `browser` open/focus/close routing and `findMainWindow()` exclusion of `BrowserWindowScene.id`.
2. `testBrowserPopOutAndDockBackPreservesExactWebViewInstance`: create a browser tab in `AppState`, record `ObjectIdentifier(tab.webView)`, call `popOutBrowserTab(tab.id)` then `dockBackBrowserTab()` (and simulate `handleBrowserWindowDidClose()`), assert identical `ObjectIdentifier(tab.webView)` and zero reload.
3. `testBrowserSessionMigrationPreservesTabsOnEphemeralPersist`: open tab under `"new:/tmp/demo"`, call `browserSessions.migrate(from: "new:/tmp/demo", to: "/tmp/sessions/s1.jsonl")`, verify tab migrates cleanly without duplicating.
4. `testComposerAttachmentInjectionAndUndo`: call `controller.injectComposerAttachment(pngAttachment)`, assert `consumeComposerAttachmentMutations()` returns it; invoke Undo closure and assert `removedIDs` contains `pngAttachment.id`.
5. `testLinkRoutingPolicyDispatch`: verify `AppState.openWebURL` opens built-in tab for `http://localhost:5173` under `.localDevOnly`, does not open built-in tab for `https://example.com` under `.localDevOnly`, and opens built-in tab for `https://example.com` under `.allInPanel`.
6. `testBrowserInspectorDynamicWidthLimit`: verify `maxInspectorWidth(..., isBrowserActive: true)` exceeds `720pt` on a `1600pt` window while still preserving `minCenterColumnWidth = 320pt`.
7. `testJumpToBrowserAnnotation`: add a `.browser(tabID:url:title:selector:)` annotation, call `jumpToAnnotation`, verify Inspector opens and activates `.browser(id: tabID)`.

- [ ] **Step 4: Run full verification & regression matrix**

Run:
- `python3 Tools/SmokeTest/verify-localization.py` → Expected: 0 missing keys, 0 specifier mismatches
- `./Tools/SmokeTest/run-localization.sh` → Expected: PASS
- `./Tools/SmokeTest/run-stage5-core.sh` → Expected: ALL PASS (core tests + 8 guardrails)
- `./Tools/SmokeTest/run-stage4-core.sh` → Expected: ALL PASS
- `./Tools/SmokeTest/run-stage3-core.sh` → Expected: ALL PASS
- `./Tools/SmokeTest/run-stage2-core.sh` → Expected: ALL PASS
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -skipPackagePluginValidation -only-testing:PiCodeTests/Stage5Tests test` → Expected: ALL PASS
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -configuration Debug -skipPackagePluginValidation build` → Expected: `BUILD SUCCEEDED`
- `xcodebuild -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -configuration Release -skipPackagePluginValidation build` → Expected: `BUILD SUCCEEDED`

- [ ] **Step 5: Commit Task 7**

```bash
git add PiCode/Features/Settings/SettingsView.swift PiCode/Localizable.xcstrings Tools/SmokeTest/run-stage5-core.sh PiCodeTests/Stage5Tests.swift
git commit -m "feat: add Stage 5 browser settings, localization, guardrails, and XCTest coverage"
```
