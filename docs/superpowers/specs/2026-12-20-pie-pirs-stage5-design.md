# Pie（PiCode）阶段 5 设计文档：原生内嵌开发浏览器面板、多形态零重载窗口与人机可视化调试闭环

- **日期：** 2026-12-20
- **状态：** Draft (Pending User Review)
- **仓库：** `/Users/bytedance/Documents/pi-rs-community/Pie`
- **基线规划：** 基于 Stage 4（Universal Text Annotations & Floating Sidecar Chat）合入 `main` 后切出独立分支 `feat/pirs-workbench-stage5`
- **目标平台：** macOS 27.0+（Xcode 27.3 / `MacOSX27.3.sdk` / Swift 6.0 / Liquid Glass）

---

## 1. 意图与产品愿景（Intent & Why）

经过阶段 1–4 的演进，`Pie` 已经具备完整的原生 coding-agent 工作台能力：多会话侧边栏、流式 Markdown 对话、底部双模式终端（`SwiftTerm` PTY + `Pi bash`）、右栏多标签 Inspector（`Changes`、`Context`、`CodeEditorTabView`、`DiffReviewView`、`ToolArtifact`）、全域文本批注，以及浮窗/独立弹窗全功能 Sidecar 对话。

但在前端、全栈与 Web 工具开发中，最后一个高频上下文割裂仍未打通：
- 开发者在嵌入式终端或 Agent bash 中启动了 `http://localhost:5173` / `http://localhost:3000`，仍需不断切换到 Chrome/Safari 查看渲染效果；
- 发现视觉错位、Console 异常或接口 500 报错时，需要手动切回系统截图、复制堆栈、再手工查找对应组件文件，贴回 Pie 对话框；
- 在单屏或分屏工作流下，外部浏览器窗口与 Pie 互相遮挡，缺乏与当前会话绑定的预览态与一键送入 Main / Sidecar 对话的原生通路。

**阶段 5 的核心目标：** 在 **纯 Pie 侧（零改动 `pi-rs`、零新增第三方 SPM 依赖）** 集成一款面向 AI Coding 场景的原生 macOS 27 开发浏览器面板（覆盖调研中的 **Phase 1 + Phase 2**，并为 **Phase 3 Agent 主动操控** 预留清晰接口接缝）：

1. **原生高速开发预览浏览器（Phase 1）：** 基于系统 `WKWebView` 构建可保活的多标签浏览器，支持地址栏、导航历史、缩放与移动端/桌面端视口预设、按项目隔离的登录态 Profile、Safari Web Inspector 调试，以及对话/终端中本地开发地址的一键直达与自动嗅探。
2. **双形态零重载承载：** 默认作为右栏 `InspectorView` 的一等动态标签（`.browser(id:)`）与代码/Diff 共存，同时支持一键弹出至独立伴随窗口（`BrowserWindowScene`）或随时收回主窗，切换期间共享同一个活体 `WKWebView`，**页面 DOM、表单输入、滚动位置与 HMR WebSocket 零中断、零刷新**。
3. **人 → AI 可视化调试闭环（Phase 2）：** 内置双世界（Page World + Isolated World）JS Bridge，提供可折叠 Console / Network 诊断抽屉、元素吸管（Element Picker，自动提取 Selector、样式摘要与 React/Vue 开发期源码线索）、以及**一键截图（全视口或选中元素裁剪）直插 Main / Sidecar Composer 附件**，并无缝融入 Stage 4 的 `ReviewAnnotation` 批注体系。

---

## 2. 已锁定的产品与架构决策

| 决策项 | 选定方案 |
|---|---|
| 首轮范围 | **Phase 1 + Phase 2**（原生开发预览 + 截图/Console/Network/元素吸管发给 AI），纯 Pie 侧交付，不改 `pi-rs`；预留 Phase 3 自动化接缝 |
| 浏览器引擎 | **AppKit `WKWebView` 子类（`PiWebView`）+ `NSViewRepresentable` 容器托管**（不采用功能受限的 SwiftUI `WebView`/`WebPage`，绝不内嵌 CEF/Chromium） |
| 承载形态 | **右栏 Inspector 动态标签（`InspectorTab.browser(id: UUID)`）+ 单实例独立伴随窗口（`BrowserWindowScene`）**，两形态零重载共享同一 `PiWebView` 实例 |
| 链接分流策略 | **本地开发地址（`localhost` / `127.0.0.1` / `[::1]` / `.local`）默认在 Pie 浏览器面板打开，外网链接默认走系统默认浏览器**；在 `Settings → General` 提供 3 档切换 |
| 数据与登录态隔离 | 默认 **按项目隔离的持久化 Profile**（`WKWebsiteDataStore(forIdentifier:)`，由规范化项目路径派生确定性 UUIDv5）；支持单标签切换无痕（`.nonPersistent()`）与一键清缓存 |
| 依赖边界 | **零新增第三方 SPM 包**；仅使用 Apple 系统框架（`WebKit`、`AppKit`、`SwiftUI`、`Foundation`），复用现有 Hugeicons 资产 |

---

## 3. 目标、非目标与反目标

### 3.1 目标（Goals）
1. **保活式多标签浏览器内核：** 建立 `BrowserSessionManager`（与 `TerminalSessionManager` 生命周期同构），支持按会话管理浏览器标签、ephemeral 会话落盘迁移（`migrate(from:to:)`）、关闭清理与应用退出释放。
2. **无缝融入现有三栏与独立窗口壳层：**
   - 将 `.browser(id: UUID)` 纳入 `InspectorTab` / `InspectorWorkspace`，接入 `RootView` 工具栏（快捷键 `⌥⌘B`）与 `PaletteCommand`；
   - 允许浏览器标签激活时动态突破 `720pt` 的静态右栏上限（同时保底主对话宽度 `≥ 320pt`），并提供 `Responsive / Desktop 1280 / Tablet 768 / Mobile 390` 视口预设；
   - 在 `PiCodeApp` + `AppSceneRouter` 新增 `BrowserWindowScene`，支持弹出至独立窗口、Always-on-Top 置顶与一键收回主窗，全程零重载。
3. **本地开发零摩擦入口：**
   - `MarkdownView`（`PiCodeLinkHandler`）与嵌入式终端（`PiTerminalView.requestOpenLink`）按 `BrowserLinkRoutingPolicy` 智能分流；
   - 监听 `PiTerminalView.dataReceived(slice:)` 与 `bash` 工具输出，自动嗅探本地 Dev Server URL（含 `0.0.0.0` 自动规范化为 `localhost`），在终端顶栏和浏览器起始页展示一键预览芯片。
4. **内置诊断与 AI 上下文回传：**
   - Page World 轻量遥测脚本采集 `console.*`、`window.onerror`、`unhandledrejection` 与 `fetch`/`XMLHttpRequest` 元数据，呈现于浏览器底部可折叠诊断抽屉；
   - Isolated `WKContentWorld` 托管 Element Picker，悬停高亮元素，点击提取 Selector / 尺寸 / 样式 / 截断 HTML / React & Vue 源码路径，并支持基于元素视口坐标精准裁剪局部截图；
   - 为 `PiSessionController` + `ComposerView` 补齐编程式图片附件注入通道（带 Undo Toast），支持将网页全视口/元素截图、Console 报错、Network 失败请求、元素上下文与划词内容直发 **Main Chat** 或 **Sidecar Chat**，同时扩展 Stage 4 `AnnotationSource` 支持 `.browser(...)` 批注与点击跳回对应标签。
5. **ATS、自签名证书与焦点感知快捷键：**
   - 配置仅放宽 Web 内容加载的 `NSAppTransportSecurity`（`NSAllowsLocalNetworking` + `NSAllowsArbitraryLoadsInWebContent`）；
   - 对 `localhost`/`127.0.0.1` 的本地自签名 HTTPS 证书提供显式用户确认的会话级放行；
   - 当焦点在浏览器内时，`⌘R`（刷新）、`⇧⌘R`（忽略缓存强刷）、`⌘L`（聚焦地址栏）、`⌘F`（页内查找）、`⌘[`/`⌘]`（后退/前进）、`⌘+`/`⌘-`/`⌘0`（缩放）、`⇧⌘C`（元素吸管）归浏览器消费，焦点移出后 100% 归还全局快捷键。
6. **完备的双语本地化与验证体系：** 全量 `en` + `zh-Hans` 译文，新增 `Stage5CoreTest.swift` + `run-stage5-core.sh` 与 `PiCodeTests/Stage5Tests.swift`。

### 3.2 非目标（Non-Goals）
- 不在本阶段修改 `pi-rs` 任何源码、RPC 协议或启动参数（Phase 3 的 Agent 主动控制浏览器留待 Stage 6，本阶段仅在 `BrowserSessionManager` 预留清晰接口）。
- 不引入 CEF、Electron、Chromium 或外部 Playwright 二进制。
- 不实现通用消费级浏览器功能（书签同步、密码管理器、Chrome 扩展商店、多配置文件切换器、历史全文搜索数据库）。
- 不支持同时打开多个独立浏览器窗口（首轮沿用 `AppSceneRouter` 单实例 `Window` 约定，独立窗口内支持标签切换）。

### 3.3 反目标（Anti-Goals — 即使技术可用也视为失败）
- **网页画布玻璃化（Glass-on-WebContent）：** 给网页渲染区或诊断抽屉正文套 `.glassEffect` 或半透明背景（违背 Stage 3 材质分层铁律）。
- **向网页 JS 暴露宿主能力：** 注入网页的脚本桥只允许**单向遥测上报**，绝不允许网页 JS 调用本地文件读写、终端命令、剪贴板读取或 Pi RPC。
- **宽泛跳过 TLS 校验：** 绝不对非 loopback（非 `localhost` / `127.0.0.1` / `::1`）域名自动放行无效证书。
- **`WKScriptMessageHandler` 强引用泄漏：** 直接把 `ManagedBrowserTab` 或 `PiWebView` 传给 `WKUserContentController.add(_:name:)` 导致标签关闭后 WebContent 进程常驻泄漏。
- **使用 SwiftUI `WebView` 替代 `WKWebView` 造成功能阉割：** 已实测 `MacOSX27.3.sdk` 中 SwiftUI `WebPage` / `WebView` 缺失 `createWebViewWithConfiguration`、`pageZoom`、`find(_:)`、`WKDownload` 及保留原生菜单的右键菜单扩展能力，因此必须以 `WKWebView` 为核心宿主。
- **污染零第三方依赖层：** 在 `PiCode/Models/`、`PiCode/Services/`、`PiCode/Shared/` 引入第三方 SPM 模块，破坏 `Tools/SmokeTest/run-stage*-core.sh` 独立 `swiftc` 编译。

---

## 4. 架构总览与技术基线

### 4.1 `MacOSX27.3.sdk` 实测能力依据

经核验本机 `/Applications/Xcode.app/.../MacOSX.sdk` 的 `WebKit.swiftinterface`、`_WebKit_SwiftUI.swiftinterface` 与 `WKWebView.h` / `WKUIDelegate.h`：
- `WKWebView` 在 macOS 27.0+ 原生提供：`isInspectable`（Safari Web Inspector）、`takeSnapshot(configuration:)`（支持 `WKSnapshotConfiguration.rect` 区域裁剪）、`pageZoom`、`underPageBackgroundColor`、`allowsBackForwardNavigationGestures`、`find(_:configuration:)`、`callAsyncJavaScript(_:arguments:in:contentWorld:)`、`WKWebsiteDataStore(forIdentifier:)`、`WKUIDelegate.webView(_:createWebViewWith:for:windowFeatures:)` 与 AppKit `willOpenMenu(_:with:)`。
- SwiftUI `WebView` + `WebPage` 虽支持 `@Observable`，但缺少弹窗新建关联页面、`pageZoom`、页内查找与增量右键菜单，故采用 `PiWebView: WKWebView` 配合 `@Observable ManagedBrowserTab` 暴露响应态给 SwiftUI，兼得 SwiftUI 声明式 UI 与 AppKit 底层 100% 掌控力。

### 4.2 系统拓扑图

```text
┌─────────────────────────────────────────────────────────────────────────────────┐
│  Entry Points                                                                   │
│  Toolbar (⌥⌘B) · Palette · Markdown Link · Terminal ⌘-Click · DevServer Chip    │
└───────────────────────────────────────┬─────────────────────────────────────────┘
                                        ▼
┌─────────────────────────────────────────────────────────────────────────────────┐
│  AppState                                                                       │
│  ├── browserSessions: BrowserSessionManager   (lifecycle mirrors terminalSessions)│
│  │     └── [UUID: ManagedBrowserTab]                                            │
│  │           ├── PiWebView (WKWebView, alive across tab switches & pop-out)     │
│  │           ├── WKWebsiteDataStore (project-isolated UUIDv5 / ephemeral)       │
│  │           ├── Page World Telemetry Bridge (console / errors / fetch / XHR)   │
│  │           ├── Isolated World Inspector Bridge (Element Picker / Highlight)   │
│  │           └── Diagnostics Ring Buffers (consoleLogs / networkEntries)        │
│  ├── inspectorWorkspaces: [sessionKey: InspectorWorkspace (.browser(id:))]      │
│  ├── poppedOutBrowserTabID: UUID?  +  sceneRouter (BrowserWindowScene)          │
│  └── activeController / activeSidecarController                                 │
└──────────────┬───────────────────────────────────────────────┬──────────────────┘
               │ (zero-reload NSView reparenting)              │ (Phase 2 AI Loop)
     ┌─────────┴──────────┐                         ┌──────────┴──────────┐
     ▼                    ▼                         ▼                     ▼
┌────────────────┐  ┌────────────────┐     ┌─────────────────┐   ┌────────────────┐
│ InspectorView  │  │BrowserWindowView│    │ ComposerView    │   │ReviewAnnotation│
│ (.browser tab) │  │ (Pop-out Window)│    │ (PNG Attachment │   │ Pool + Sidecar │
│ + Width Sync   │  │ + Always-on-Top │    │  + Undo Toast)  │   │ (.browser src) │
└────────────────┘  └────────────────┘     └─────────────────┘   └────────────────┘
```

### 4.3 工程配置与图标资产基线
- **工程结构：** 延续 `PBXFileSystemSynchronizedRootGroup`，新建源码放入 `PiCode/` 自动入主 target，新建测试放入 `PiCodeTests/` 自动入测试 target；命令行 `xcodebuild` 携带 `-skipPackagePluginValidation`。
- **ATS 配置：** 当前 `project.pbxproj` 使用 `GENERATE_INFOPLIST_FILE = YES` 且无自定义 plist。阶段 5 新增极简 `PiCode/Info.plist`（在 `project.pbxproj` 的 Debug/Release 配置中设置 `INFOPLIST_FILE = PiCode/Info.plist`，同时保留 `GENERATE_INFOPLIST_FILE = YES` 让 Xcode 自动合并现有 `INFOPLIST_KEY_*` 项），仅声明：
  ```xml
  <key>NSAppTransportSecurity</key>
  <dict>
      <key>NSAllowsLocalNetworking</key>
      <true/>
      <key>NSAllowsArbitraryLoadsInWebContent</key>
      <true/>
  </dict>
  ```
  `NSAllowsArbitraryLoadsInWebContent` 是 Apple 官方专门只对 `WKWebView` 放宽 HTTP 网页浏览的键，**不会**降低 App 自身 `URLSession`（API 请求/更新检查）的 HTTPS 安全约束。
- **已有可复用 Hugeicons（零新增矢量资产即可交付）：**
  `globe`（浏览器主图标）、`arrow-left-01` / `arrow-right-01`（前进后退）、`refresh` / `cancel-circle`（刷新/停止/关闭）、`add-01`（新建标签）、`arrow-up-right-01`（弹出独立窗/外置打开）、`lock` / `lock-open`（HTTPS/HTTP 状态）、`image-01`（截图发送）、`magic-wand-01`（元素吸管）、`terminal`（诊断抽屉）、`alert-01`（错误计数）、`search-01`（页内查找）、`settings-02`（视口与页面菜单）、`copy-01`、`delete-01`、`message-multiple-01`（发往 Sidecar）、`more-horizontal`。

---

## 5. 详细设计（Detailed Design）

### 5.1 零依赖核心模型与纯逻辑服务（`PiCode/Models/` & `PiCode/Services/`）

以下文件仅依赖 `Foundation` / `CoreGraphics` / `CryptoKit`（均为系统框架，零第三方 SPM 依赖），可直接由 `Tools/SmokeTest/run-stage5-core.sh` 编译单测。

#### 5.1.1 `InspectorTab` 扩展（`PiCode/Models/InspectorWorkspace.swift`）
```swift
enum InspectorTab: Hashable, Identifiable, Sendable {
    case changes
    case context
    case file(path: String)
    case diff(path: String, source: DiffSource)
    case tool(itemId: String)
    case browser(id: UUID)

    var id: String {
        switch self {
        // ...existing cases...
        case .browser(let id): return "browser:\(id.uuidString)"
        }
    }

    var isPinned: Bool {
        switch self {
        case .changes, .context: return true
        case .file, .diff, .tool, .browser: return false
        }
    }
}
```

#### 5.1.2 浏览器核心模型（`PiCode/Models/BrowserModels.swift`）
- **`BrowserLinkRoutingPolicy: String, Codable, CaseIterable, Identifiable, Sendable`**
  - `.localDevOnly`（默认）：本地开发地址在 Pie 浏览器面板打开，外网链接走系统默认浏览器；
  - `.allInPanel`：所有 `http` / `https` 链接在 Pie 浏览器面板打开；
  - `.alwaysExternal`：所有点击链接走系统默认浏览器（仅手动打开浏览器或点击“预览”芯片才进面板）。
  - 提供纯函数 `shouldOpenInBuiltInBrowser(_ url: URL) -> Bool`（`⌘+⌥` 或显式菜单动作可按次覆盖）。
- **`BrowserProfileMode: String, Codable, CaseIterable, Identifiable, Sendable`**
  - `.projectIsolated`（默认）：基于 `CanonicalPath.of(projectPath)` 派生确定性 UUIDv5（namespace UUID 固定为 Pie 专属常量，内部使用纯 Swift RFC 4122 SHA-1/UUIDv5 算法），传给 `WKWebsiteDataStore(forIdentifier:)`；
  - `.ephemeral`：使用 `WKWebsiteDataStore.nonPersistent()`。
- **`BrowserViewportPreset: String, CaseIterable, Identifiable, Sendable`**
  - `.responsive`（填满面板，100% 宽度，无强制视口模拟）
  - `.desktop1280`（固定逻辑宽度 `1280pt`，当容器宽 `< 1280` 时计算推荐 `fitZoom = max(0.35, containerWidth / 1280)`）
  - `.tablet768`（逻辑宽度 `768pt`）
  - `.mobile390`（逻辑宽度 `390pt` × `844pt` 居中画布，可选切换移动 UA）
- **`BrowserURLNormalizer`**（纯函数，全面覆盖用户输入）：
  - 支持简写：`:5173` / `:3000/dashboard` → `http://localhost:5173` / `http://localhost:3000/dashboard`；
  - 支持无 scheme 本地地址：`localhost:5173`、`127.0.0.1:8080`、`[::1]:4000`、`app.local:3000` → 自动补 `http://`；
  - 支持无 scheme 外网域名（含 `.` 且无空格，如 `developer.apple.com`）→ 自动补 `https://`；
  - 拒绝非 `http`/`https`/`about` scheme（显式拦截 `javascript:`、`data:`、`file:` 等地址栏注入；`about:blank` 允许作为空白起始态）；
  - `isLocalDevelopmentURL(_ url: URL) -> Bool`：识别 `localhost`、`*.localhost`、`127.0.0.1`、`::1`、`0.0.0.0`、`*.local` 与私网回环。
- **`LocalDevURLDetector`**（纯函数，供 PTY 终端与 `bash` 工具输出复用）：
  - 先剥离 ANSI CSI/OSC 控制序列（例如 Vite 彩色的 `\u{001B}[36mhttp://localhost:5173/\u{001B}[0m`）；
  - 正则提取 `https?://(localhost|127\.0\.0\.1|\[::1\]|0\.0\.0\.0|[a-zA-Z0-9-]+\.local)(:\d{2,5})?(/[^\s"'<>)\]]*)?`；
  - 剥离尾部标点（`,`、`.`、`;`、`)`）；
  - 将 `0.0.0.0` 规范化为 `localhost`（因为 `0.0.0.0` 无法在 Safari/WebKit 中直接稳定访问）；
  - 按 `(scheme, host, port)` 去重，单会话最多保留最近 `6` 个活跃检测到的 URL，最新的置顶。
- **诊断与元素拾取数据结构：**
  ```swift
  struct BrowserConsoleEntry: Identifiable, Equatable, Sendable {
      enum Level: String, Codable, Equatable, Sendable { case log, info, warn, error }
      let id: UUID
      let timestamp: Date
      let level: Level
      let message: String
      let stack: String?
      let sourceURL: String?
      let lineNumber: Int?
  }

  struct BrowserNetworkEntry: Identifiable, Equatable, Sendable {
      enum Kind: String, Codable, Equatable, Sendable { case fetch, xhr }
      let id: UUID
      let timestamp: Date
      let kind: Kind
      let method: String
      let url: String
      let status: Int?        // nil 表示网络错误/CORS/中断
      let durationMs: Int?
      let errorText: String?
      var isFailure: Bool { errorText != nil || (status.map { $0 >= 400 } ?? true) }
  }

  struct BrowserPickedElement: Equatable, Sendable {
      let pageURL: String
      let pageTitle: String
      let selector: String
      let tagName: String
      let idAttribute: String?
      let classNames: [String]
      let textPreview: String
      let outerHTMLSnippet: String        // 截断 ≤ 1,500 chars
      let boundingRect: CGRect            // CSS 视口坐标，用于 takeSnapshot 局部裁剪
      let computedStyles: [String: String] // 关键样式摘要（display/position/font/color/bg/padding/margin）
      let frameworkHint: String?          // e.g. "React <CheckoutButton> (src/components/CheckoutButton.tsx:42)"
  }
  ```
- **`BrowserBridgeMessageParser`**：将来自 `WKScriptMessage.body` 的 JSON 字典安全解析为强类型 `BrowserBridgeEvent`（`.console(...)`、`.pageError(...)`、`.network(...)`、`.elementHovered(...)`、`.elementPicked(...)`、`.pickerCancelled`），对超长字符串执行严格上限裁剪（单条 console message ≤ 4,000 chars，stack ≤ 2,000 chars，outerHTML ≤ 1,500 chars），防止恶意或异常页面撑爆内存。
- **`BrowserContextFormatter`**：将 `BrowserPickedElement`、单条/批量 `BrowserConsoleEntry` 或 `BrowserNetworkEntry` 格式化为清晰紧凑的 Markdown 块，便于插入 Main / Sidecar Composer。

#### 5.1.3 扩展 `AnnotationSource`（`PiCode/Models/ReviewAnnotation.swift`）
- 新增 case：
  ```swift
  case browser(tabID: UUID, url: String, title: String?, selector: String?)
  ```
- 同步更新：
  - `compactBadgeText`：优先显示 `host:port`（如 `localhost:5173`）或 `Browser`；
  - `displayTitle`：优先显示 `title`（非空），否则 `host`；
  - `ReviewAnnotationFormatter`：`sectionHeading` 输出 `### Browser (\`<url>\`)`（含可选 selector），`directHeader` 输出 `Regarding \`<url>\``；
  - `AppState.jumpToAnnotation(_:)`：命中 `.browser(tabID:, url:, ...)` 时，若 `tabID` 仍在 `browserSessions` 中则聚焦该标签（停靠或独立窗），否则打开一个新浏览器标签加载 `url`。

#### 5.1.4 偏好持久化扩展（`PiCode/Services/PreferencesStore.swift`）
新增 4 个纯 Swift 持久化字段（零第三方依赖）：
- `var browserLinkRoutingPolicy: BrowserLinkRoutingPolicy`（UserDefaults key `"browserLinkRoutingPolicy"`，默认 `.localDevOnly`）
- `var browserDefaultProfileMode: BrowserProfileMode`（key `"browserDefaultProfileMode"`，默认 `.projectIsolated`）
- `var browserAlwaysOnTop: Bool`（key `"browserAlwaysOnTop"`，默认 `false`）
- `var detectTerminalDevServerURLs: Bool`（key `"detectTerminalDevServerURLs"`，默认 `true`）

---

### 5.2 保活式浏览器内核与管理层（`PiCode/Features/Browser/`）

#### 5.2.1 `ManagedBrowserTab` & `BrowserSessionManager`（`PiCode/Features/Browser/BrowserSessionManager.swift`）
设计模式 100% 对齐 [TerminalSessionManager.swift](file:///Users/bytedance/Documents/pi-rs-community/Pie/PiCode/Features/Session/TerminalSessionManager.swift)：
- `@Observable @MainActor final class ManagedBrowserTab: Identifiable`:
  - `let id: UUID`
  - `private(set) var sessionKey: String`
  - `let projectPath: String`
  - `let profileMode: BrowserProfileMode`
  - `let webView: PiWebView`（创建后一直由 `ManagedBrowserTab` 持有，绝不因 SwiftUI 视图卸载而重建）
  - 响应态属性：`currentURL: URL?`、`addressText: String`、`title: String`、`isLoading: Bool`、`estimatedProgress: Double`、`canGoBack: Bool`、`canGoForward: Bool`、`hasOnlySecureContent: Bool`、`lastLoadError: String?`、`pageZoom: CGFloat`、`viewportPreset: BrowserViewportPreset`、`isDiagnosticsDrawerVisible: Bool`、`isElementPickerActive: Bool`、`lastPickedElement: BrowserPickedElement?`、`isFindBarVisible: Bool`、`findQuery: String`、`findMatchFound: Bool?`
  - 诊断环形缓冲：`consoleLogs: [BrowserConsoleEntry]`（上限 `500`）、`networkEntries: [BrowserNetworkEntry]`（上限 `300`），派生 `errorCount: Int`（`consoleLogs` 中 `.error` + `networkEntries` 中 `isFailure`）。
  - 证书单次放行表：`private var trustedLoopbackHosts: Set<String> = []`（仅内存级，会话/标签销毁即清空）。
  - 生命周期清理 `tearDown()`：`webView.stopLoading()`、`webView.navigationDelegate = nil`、`webView.uiDelegate = nil`、`webView.configuration.userContentController.removeAllScriptMessageHandlers()`、`webView.configuration.userContentController.removeAllUserScripts()`、`webView.removeFromSuperview()`。
- `@Observable @MainActor final class BrowserSessionManager`:
  - `private var tabsByID: [UUID: ManagedBrowserTab] = [:]`
  - `private var detectedDevURLsBySession: [String: [URL]] = [:]`
  - `private var recentURLsByProject: [String: [URL]] = [:]`（每项目最多 8 条，轻量持久化到 `<Application Support>/PiCode/browser-history.json`）
  - 核心方法：
    - `createTab(forSessionKey:projectPath:initialURL:profileMode:) -> ManagedBrowserTab`
    - `tab(id: UUID) -> ManagedBrowserTab?`
    - `tabs(forSessionKey: String) -> [ManagedBrowserTab]`
    - `migrate(from oldKey: String, to newKey: String)`（与 `terminalSessions.migrate` 同步调用！）
    - `closeTab(id: UUID)` / `closeTabs(forSessionKey: String)` / `stopAll()`
    - `recordDetectedDevURL(_ url: URL, forSessionKey: String)`
    - `detectedDevURLs(forSessionKey: String) -> [URL]`
- **为 Phase 3（Agent 主动操控）预留的内部协议接缝：**
  ```swift
  /// Phase 3 forward seam: allows a future LocalBrowserMCPServer to drive live
  /// browser tabs through the exact same state machine and visual takeover UI.
  @MainActor
  protocol BrowserAutomationHost: AnyObject {
      func ensureActiveTab(forSessionKey key: String, projectPath: String) -> ManagedBrowserTab
      func navigate(tabID: UUID, url: URL) async throws
      func captureSnapshotPNG(tabID: UUID, clipRect: CGRect?) async throws -> Data
      func diagnosticsSummary(tabID: UUID, maxEntries: Int) -> (console: [BrowserConsoleEntry], network: [BrowserNetworkEntry])
  }
  ```
  `BrowserSessionManager` 在阶段 5 直接遵循 `BrowserAutomationHost`，后续 Phase 3 只需叠加 MCP 协议层与 `snapshot`/`act` isolated-world JS 命令，无需重构任何 UI 或状态管理。

#### 5.2.2 `PiWebView` 与委托实现（`PiCode/Features/Browser/PiWebView.swift`）
- **防泄漏消息转发器：**
  ```swift
  private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
      weak var target: (any WKScriptMessageHandler)?
      init(_ target: any WKScriptMessageHandler) { self.target = target }
      func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
          target?.userContentController(controller, didReceive: message)
      }
  }
  ```
- **`PiWebView: WKWebView` 定制：**
  - `isInspectable = true`（用户随时右键 → **Inspect Element** 打开 Safari Web Inspector）；
  - `allowsBackForwardNavigationGestures = true`；
  - `underPageBackgroundColor` 同步 `AppTheme.background`（深色模式 `#171717` / 浅色 `#FFFFFF`，消除白屏闪烁）；
  - **右键菜单增量扩展 `override func willOpenMenu(_ menu: NSMenu, with event: NSEvent)`**：
    - 保留 WebKit 原生全部菜单项（含 **Inspect Element**、Copy、Reload、Copy Link 等）；
    - 在顶部插入分组分割线与 Pie 专属动作：
      - 若当前网页存在非空选区（通过缓存或轻量同步选区状态）：`Annotate Selection…`、`Ask Sidecar`、`Quote in Main Chat`；
      - 始终提供：`Pick Element for AI`、`Send Screenshot to Main`、`Send Screenshot to Sidecar`、`Open in Default Browser`。
- **`WKNavigationDelegate` 行为：**
  - `decidePolicyFor navigationAction`：
    - 拦截非 `http`/`https`/`about` scheme（防止网页拉起未授权自定义 URL scheme）；
    - 设置 `preferences.preferredHTTPSNavigationPolicy` / `upgradeKnownHostsToHTTPS = false` 保护本地 HTTP 开发站点；
    - 中键或 `⌘+点击` 链接在同会话新开 `.browser(id:)` 标签；
  - `didReceive challenge`（本地开发自签名 HTTPS 证书支持）：
    - 仅当 `challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust` **且** `BrowserURLNormalizer.isLoopbackHost(challenge.protectionSpace.host)` 时：
      - 若该 host 已在当前标签的 `trustedLoopbackHosts` 中 → `.useCredential(URLCredential(trust: serverTrust))`；
      - 否则弹出简洁原生确认提示（“Trust self-signed certificate for `localhost:5173` for this browser session?”），用户确认后加入 `trustedLoopbackHosts` 并放行，拒绝则 `.cancelAuthenticationChallenge`；
    - 非 loopback 域名 **一律** `.performDefaultHandling`（严格保留系统 TLS 校验）。
  - `didFailProvisionalNavigation` / `didFail`：排除 `NSURLErrorCancelled`（快速连续跳转或重定向触发的正常取消），其余错误呈现在内置简洁错误页（带 `Retry`、`Open in External Browser`、`Ask Sidecar About This Error`）。
- **`WKUIDelegate` 行为：**
  - `createWebViewWithConfiguration`：
    - 若目标为标准 `target="_blank"` 链接且无需 opener 弹窗：在当前会话新开一个 `.browser(id:)` 标签并加载该 `request`；
    - 若是 `window.open`（如本地测试 OAuth 登录弹窗，必须共享传入的 `configuration` 才能维持 `window.opener`）：使用传入的 `configuration` 创建一个关联 `ManagedBrowserTab` 在同会话新开标签并返回其 `webView`（并在 `webViewDidClose(_:)` 时自动关闭该标签）！
  - 原生实现 `runJavaScriptAlertPanelWithMessage`、`runJavaScriptConfirmPanelWithMessage`、`runJavaScriptTextInputPanelWithPrompt` 与 `runOpenPanelWith`（`NSOpenPanel` 文件上传支持）。

#### 5.2.3 零重载视图宿主（`PiCode/Features/Browser/BrowserWebViewHost.swift`）
- `struct BrowserWebViewHost: NSViewRepresentable`：
  - `makeNSView` 返回一个轻量 `BrowserContainerNSView`；
  - `updateNSView` 检查 `webView.superview !== container`：若不相等，先 `webView.removeFromSuperview()`，再添加到 `container` 并贴合 `bounds`（Auto Layout 四边约束为 0）。
  - `dismantleNSView` **绝不销毁 `webView`**，仅在 `webView.superview === container` 时将其从该 container 摘除；若该 `webView` 已被迁入 `BrowserWindowView`（另一个 container），则什么也不做！
  - 这保证了 **Inspector ↔ Pop-out Window** 切换以及 **切走 Diff/Code Tab 再切回 Browser Tab** 全程零刷新、零白屏、零 HMR 断连。

---

### 5.3 双形态承载、宽度协商与焦点快捷键仲裁

#### 5.3.1 右栏 Inspector 与宽度协商（`RootView.swift`、`InspectorView.swift`、`AppState.swift`）
- **`InspectorView.swift`：**
  - `InspectorTabBar` 渲染 `.browser(id:)` 动态标签（使用 `globe` 图标 + 页面标题或 host，加载中显示紧凑 `ProgressView`，有未读错误时显示小红点，右键菜单支持 `Close`、`Close Others`、`Pop Out to Window`、`Duplicate Tab`、`Copy URL`、`Open in Default Browser`）；
  - 在标签栏最右侧增加 `+`（或 `globe`）快速按钮，一键在当前会话新建浏览器标签；
  - 当该 `.browser(id:)` 当前处于 **已弹出独立窗口（`state.poppedOutBrowserTabID == id`）** 时，右栏该标签内容区显示一张克制的占位卡片（“Showing in standalone Browser window” + **`Bring Back Here`** 与 **`Focus Window`** 两个按钮），避免两个窗口争抢同一个 `NSView`！
- **动态最大宽度协商（`AppState.swift` + `RootView.swift`）：**
  - 当前 `AppState.maxInspectorWidthCap = 720` 对浏览器预览过窄。升级为：
    ```swift
    static let maxBrowserInspectorWidthCap: CGFloat = 1400
    static let idealBrowserInspectorWidth: CGFloat = 560
    ```
  - 当 `activeInspectorWorkspace.activeTab` 为 `.browser` 时，`.inspectorColumnWidth` 的 `max` 动态提升至 `max(AppState.maxInspectorWidthCap, state.maxBrowserInspectorWidth)`（仍严格满足 `windowWidth - sidebarAllowance - minCenterColumnWidth`，保证对话列永远 `≥ 320pt`）；
  - 首次打开浏览器标签且当前 `inspectorWidth < 520` 时，通过复用 `InspectorSplitWidthSync`（重命名或泛化为 `InspectorWidthSync(revision:targetWidth:)`）自动平滑拓宽至舒适预览宽度，用户事后可随时自由拖窄回 `300pt`。

#### 5.3.2 单实例独立伴随窗口（`BrowserWindowScene` & `BrowserWindowView.swift`）
- 在 `AppSceneRouter.swift` 中新增：
  - `enum BrowserWindowScene { static let id = "browser" }`
  - `isBrowserWindowVisible`、`openBrowserWindow()`、`closeBrowserWindow()`、`findBrowserWindow()`；
  - **关键守卫：** `findMainWindow()` 必须同时排除 `SettingsWindowScene.id`、`SidecarWindowScene.id` 和 **`BrowserWindowScene.id`**！
- 在 `PiCodeApp.swift`（位于 `if let state` 测试守卫内部）注册：
  ```swift
  Window("Browser", id: BrowserWindowScene.id) {
      if let state {
          BrowserWindowView(state: state)
              .frame(minWidth: 420, idealWidth: 1080, minHeight: 420, idealHeight: 760)
              .preferredColorScheme(state.preferences.appearance.colorScheme)
              .environment(\.locale, state.preferences.effectiveLocale)
      } else {
          EmptyView()
      }
  }
  .windowToolbarStyle(.unified)
  .windowResizability(.contentMinSize)
  ```
- `BrowserWindowView` 复用 `SidecarWindowView` 经验证的 `NSWindow` 配置器模式：
  - 支持 `Always-on-Top`（`window.level = isAlwaysOnTop ? .floating : .normal`）；
  - 监听 `NSWindow.willCloseNotification`：用户点红灯关掉独立浏览器窗口时，自动将 `state.poppedOutBrowserTabID = nil`（收回回 Inspector，**不销毁网页状态**，若用户要彻底关闭标签则点标签 `×` 或 `⌘W`）；
  - 窗口顶部栏提供 **Dock Back（收回主窗）** 按钮与同会话浏览器标签切换条。

#### 5.3.3 焦点感知快捷键仲裁（`BrowserShortcutMonitor`）
与 `InspectorCloseShortcutMonitor` 同构，使用局部 `NSEvent.addLocalMonitorForEvents(matching: .keyDown)`，**仅当 `window.firstResponder` 是 `PiWebView` 或浏览器地址栏/查找栏后代时** 截获以下快捷键（避免与 `PiCodeCommands` 的 `⌘R` Reload Sessions 和 `⌘L` Focus Composer 冲突）：

| 快捷键 | 焦点在浏览器内 | 焦点在浏览器外（既有行为 100% 保留） |
|---|---|---|
| `⌥⌘B` | 全局：打开/聚焦/切换浏览器标签 | 同左 |
| `⌘L` | 聚焦并全选浏览器地址栏 | Focus Composer / Stage 4 智能批注 |
| `⌘R` / `⇧⌘R` | 刷新当前网页 / 忽略缓存强制刷新 | Reload Sessions / Rename Session |
| `⌘F` | 打开并聚焦页内查找悬浮条 | 各自面板现有查找（如 Diff Find） |
| `⌘[` / `⌘]` | 网页后退 / 前进 | 默认行为 |
| `⌘+` / `⌘-` / `⌘0` | 放大 / 缩小 / 重置 `pageZoom`（50%–200%） | 默认行为 |
| `⇧⌘C` | 切换网页 Element Picker（元素吸管） | 默认行为 |
| `⌘W` | 关闭当前浏览器动态标签（由 `InspectorCloseShortcutMonitor` 或独立窗处理） | 关闭动态标签 / 关闭窗口 |

#### 5.3.4 链接分流与终端端口嗅探
- **`MarkdownView.swift`（`PiCodeLinkHandler`）：**
  - 增加环境回调 `@Environment(\.piCodeOpenWebURL)`（由 `RootView` / `SidecarChatView` 注入，路由到 `state.openWebURL(_:)`）；
  - `state.openWebURL(_ url: URL, forceBuiltIn: Bool = false)` 根据 `preferences.browserLinkRoutingPolicy` 决定：满足条件则在当前会话复用空白浏览器标签或新建 `.browser(id:)` 标签加载，否则降级至 `WorkspaceLauncher.openWebURL(...)`。
- **`TerminalSessionManager.swift`（`PiTerminalView`）：**
  - 覆写已实证存在的 `open func requestOpenLink(source: TerminalView, link: String, params: [String: String])`：解析 `URL(string: link)` 并通过回调走同一个 `state.openWebURL(_:)`；
  - 覆写已实证存在的 `open func dataReceived(slice: ArraySlice<UInt8>)`：先执行 `super.dataReceived(slice: slice)` 保证零渲染延迟，再异步/轻节流将新增行喂给 `LocalDevURLDetector`；命中本地 URL 时通知 `BrowserSessionManager.recordDetectedDevURL(...)`。
- **`TerminalPanel.swift`：**
  - 当 `preferences.detectTerminalDevServerURLs` 开启且当前会话存在嗅探到的本地 URL 时，在终端顶栏右侧显示一枚紧凑胶囊芯片（例如 `globe` + `localhost:5173`，多端口时为下拉菜单），点击立即在浏览器面板打开该地址。

---

### 5.4 Dual-World JS Bridge 与人 → AI 调试闭环（Phase 2）

#### 5.4.1 Page-World 遥测脚本（`PiCode/Features/Browser/BrowserScripts.swift`）
- 注入时机：`WKUserScriptInjectionTime.atDocumentStart`，`forMainFrameOnly: false`（但优先标记 `isMainFrame`），目标世界 `.page`。
- 职责边界（严格只读遥测，零副作用）：
  1. 幂等守卫 `if (window.__pieTelemetryInstalled) return; window.__pieTelemetryInstalled = true;`；
  2. 包装 `console.log / info / warn / error`：保留原始调用并安全序列化参数（防循环引用 `WeakSet`，截断长对象）；
  3. 监听 `window.addEventListener('error', ...)` 与 `unhandledrejection`；
  4. 轻量包装 `window.fetch` 与 `XMLHttpRequest.prototype.open/send`：记录 `method`、`url`、`status`、`durationMs`、`errorText`，**绝不调用 `response.text()` / `response.clone()` 干扰流式响应或 SSE**；
  5. 内部按 `50ms` 节流微批次向 `window.webkit.messageHandlers.pieTelemetry.postMessage(...)` 发送，避免高频 `console.log` 循环卡死 IPC。

#### 5.4.2 Isolated-World Element Picker 脚本（`.world(name: "pie.inspector")`）
- 仅在用户点击 **Pick Element**（`⇧⌘C`）或右键菜单触发时通过 `callAsyncJavaScript(..., contentWorld: .world(name: "pie.inspector"))` 激活，停用或按 `Esc` 时完全卸载 DOM 覆盖层。
- **视觉实现：** 在 `document.documentElement` 挂载一个 `pointer-events: none`、关闭式 Shadow DOM（`attachShadow({ mode: 'closed' })`）的高亮层与标签气泡（`tag#id.class · 320×48`），彻底隔绝宿主页面 CSS 干扰。
- **点击采集数据：**
  - 阻止该次点击的默认跳转（`preventDefault()` + `stopPropagation()`），退出拾取态并上报 `BrowserPickedElement`；
  - 生成稳健短 CSS Selector（优先 `data-testid` / `id` / 语义 class + `nth-of-type` 最小路径）；
  - 提取关键 `getComputedStyle` 子集（`display`、`position`、`width`、`height`、`color`、`backgroundColor`、`fontSize`、`fontWeight`、`padding`、`margin`、`borderRadius`、`zIndex`）；
  - **框架源码线索增强（尽力而为，失败静默降级）：** 由于 React Fiber（`__reactFiber$`）与 Vue 3（`__vueParentComponent`）挂在页面世界的 DOM wrapper 上，Picker 在点选元素后通过一次极短、只读的 page-world `callAsyncJavaScript`（按临时生成的 `data-pie-pick-id` 查回节点并立即移除该属性）读取 `_debugSource`（`fileName:lineNumber`）/ 组件 `displayName` / Vue `__file` / `data-insp-path`，让 Agent 一眼定位源码文件！
- **拾取后浮动确认卡（Liquid Glass）：**
  - 在浏览器画布底部浮起一张紧凑 `.piGlassSurface` 确认条，展示拾取到的元素标签、源码线索（如有）和 4 个直达动作：
    - **Send to Main**（默认附带元素上下文 + 局部裁剪 PNG 截图，可勾选是否带图）
    - **Ask Sidecar**（同上，直发 Sidecar 对话）
    - **Add to Annotations**（加入 Stage 4 全局 `reviewAnnotations` 池，可连续挑多个元素再一次性批注发给 AI！）
    - **Dismiss**（`Esc`）

#### 5.4.3 底部可折叠诊断抽屉（`PiCode/Features/Browser/BrowserDiagnosticsDrawer.swift`）
- 位于 `BrowserTabView` 底部（拖拽顶边可调高度 `120–320pt`，默认收起，工具栏 Console 图标上显示错误数红点）；
- 严格采用不透明 `AppTheme.background`（高密度日志阅读区禁止玻璃）；
- 两个分栏：**Console**（支持 `All / Errors / Warnings` 过滤 + 关键字筛选）与 **Network**（显示 Method、Status 彩色徽标、URL 路径、耗时、失败高亮）；
- 每条记录悬停展示三个微按钮：**Send to Main**、**Ask Sidecar**、**Copy**；抽屉右上角提供 **Send All Errors to Main / Sidecar** 与 **Clear**。

#### 5.4.4 编程式图片附件注入接缝（`PiSessionController` + `ComposerView`）
目前 `ComposerView` 将 `attachments: [Attachment]` 存在视图本地 `@State` 中，尚未暴露像 `appendBlockToComposerDraft` 那样的外部编程式插入接口。阶段 5 补齐一个极干净的对称通道（Main Chat 与 Sidecar Chat 天然共用）：
- 在 `PiSessionController` 新增：
  - `private(set) var pendingInjectedAttachments: [Attachment] = []`
  - `private(set) var pendingRemovedAttachmentIDs: Set<UUID> = []`
  - `private(set) var composerAttachmentSyncTick = 0`
  - `@discardableResult func injectComposerAttachment(_ attachment: Attachment) -> (() -> Void)`：将 `attachment` 入队并递增 `composerAttachmentSyncTick`；返回的 Undo 闭包记录 `attachment.id` 到 `pendingRemovedAttachmentIDs` 并再次递增 `composerAttachmentSyncTick`。
- 在 `ComposerView` 增加 `.onChange(of: controller.composerAttachmentSyncTick)`：消费增量附件与撤回 ID，保持本地 `attachments` 数组与 `drafts` 同步。
- 截图流程（`AppState.sendBrowserScreenshot(tabID:clipRect:note:to:)`）：
  1. 调用 `tab.captureSnapshotPNG(clipRect: clipRect)`（使用 `WKWebView.takeSnapshot(configuration:)`，按 1x/2x 控制合理分辨率以节省多模态 token，例如宽度上限 `1440pt`）；
  2. 构造 `Attachment(kind: .image, fileName: "browser-screenshot-\(timestamp).png", mimeType: "image/png", byteSize: pngData.count, imageData: pngData.base64EncodedString())`；
  3. 注入目标 `PiSessionController`（Main 或 Sidecar），若同时携带元素 Markdown 上下文则一并调用 `appendBlockToComposerDraft(...)`，聚焦目标 Composer，并展示带 **Undo** 的 Toast（**绝不自动发送**，让用户补充一句指令再按 Enter）。

---

## 6. 视觉合规矩阵、设置项与本地化

### 6.1 macOS 27 材质合规矩阵

| 界面元素 | 材质策略（默认） | Reduce Transparency 回退 | 备注 |
|---|---|---|---|
| 浏览器画布（`PiWebView`） | 不透明网页内容 + `underPageBackgroundColor = AppTheme.background` | 同左 | 严禁套玻璃 |
| 顶部导航/地址栏 | 不透明 `AppTheme.background` + `0.5pt` `AppTheme.cardStroke` 底线（对齐 `InspectorTabBar` 与 `ArtifactSubHeader`） | 同左 | 独立弹窗模式下顶部采用 `.windowToolbarStyle(.unified)` 原生工具栏 |
| 底部诊断抽屉（Console/Network） | 不透明 `AppTheme.background` | 同左 | 代码/堆栈阅读区严格不透明 |
| 页内查找悬浮条（`⌘F`） | `.piGlassSurface(in: RoundedRectangle(cornerRadius: 12), interactive: true, ...)` | 实体 `AppTheme.elevated` + `AppTheme.cardStroke` | 悬浮于画布右上角 |
| Element Picker 底部确认浮卡 | `.piGlassSurface(in: RoundedRectangle(cornerRadius: 14), interactive: true, ...)` | 实体 `AppTheme.elevated` + `AppTheme.cardStroke` | 悬浮于画布底部，不遮挡主要交互区 |

### 6.2 Settings 集成（`SettingsView.swift` → `General`）
在 `General` 标签页新增 **Browser** 分组卡片（复用现有 `SettingsSection` / `SettingsRow`）：
1. **Open links in built-in browser**（下拉选择器）：
   - `Local development URLs only`（默认，`localhost` / `127.0.0.1` / `.local`）
   - `All web links`
   - `Always use default browser`
2. **Default browser storage**（下拉选择器）：
   - `Isolated per project`（默认）
   - `Temporary (ephemeral)`
3. **Detect local dev server URLs in terminal**（开关，默认开启）
4. **Keep popped-out Browser window on top**（开关，默认关闭）

### 6.3 双语本地化（`PiCode/Localizable.xcstrings`）
全部新增 UI 文案、菜单项、Tooltip、错误提示、Settings 标签与 Toast 提供完整 `en` 与 `zh-Hans` 译文，确保 `python3 Tools/SmokeTest/verify-localization.py` 与 `./Tools/SmokeTest/run-localization.sh` 零缺漏。

---

## 7. 安全、测试与架构守卫策略

### 7.1 安全不变量
1. **单向桥隔离：** 网页 JS 仅能向 `pieTelemetry` 发送受限于大小与字段白名单的日志事件，绝不暴露任何宿主命令通道。
2. **TLS 严守边界：** 仅允许用户对 loopback 主机（`localhost` / `127.0.0.1` / `::1`）显式确认会话级自签名证书；所有非 loopback 主机强制 `.performDefaultHandling`。
3. **Scheme 白名单：** 地址栏输入与 `decidePolicyFor navigationAction` 仅放行 `http`、`https`、`about`，拦截 `javascript:`、`file:` 及未知外部 scheme。
4. **单元测试隔离：** `PiCodeApp.isRunningUnitTests == true` 时不注册 `BrowserWindowScene` 活体状态，单测不依赖任何真实外网连接。

### 7.2 分层验证矩阵
1. **零依赖核心测试 + 静态架构守卫（`Tools/SmokeTest/Stage5CoreTest.swift` & `run-stage5-core.sh`）：**
   - `BrowserURLNormalizer`：`:5173`、`localhost:3000`、`127.0.0.1`、`[::1]:8080`、外网补 `https://`、拦截 `javascript:`/`file:`、`isLocalDevelopmentURL` / `isLoopbackHost` 全边界；
   - `BrowserLinkRoutingPolicy`：3 种策略 × 本地/外网/非法 URL 路由矩阵；
   - `BrowserProfileMode`：确定性 UUIDv5 跨调用稳定性、路径规范化等价性、不同项目哈希不碰撞；
   - `LocalDevURLDetector`：ANSI 颜色剥离、Vite/Next/Astro/Django/Rails 输出识别、`0.0.0.0` → `localhost` 归一化、尾部标点清理、去重与数量上限；
   - `BrowserBridgeMessageParser` & `BrowserContextFormatter`：长文本截断、循环/畸形 JSON 防御、Console/Network/Element Markdown 生成；
   - `InspectorWorkspace`（`.browser(id:)` 增删关闭焦点回退）与 `ReviewAnnotation`（`.browser(...)` 格式化与去重）；
   - **8 条源码静态守卫：**
     1. `AppSceneRouter.findMainWindow()` 排除 `SettingsWindowScene.id`、`SidecarWindowScene.id` 与 `BrowserWindowScene.id`；
     2. `PiCodeApp.swift` 在 `if let state` 守卫内注册 `BrowserWindowScene.id`；
     3. `PiWebView.swift` 使用弱引用包装（`WeakScriptMessageHandler`）注册 `WKScriptMessageHandler` 且 `tearDown()` 调用 `removeAllScriptMessageHandlers()`；
     4. `PiWebView.swift` 开启 `isInspectable = true`，且证书放行逻辑显式校验 `isLoopbackHost`；
     5. `BrowserTabView.swift` 与 `BrowserDiagnosticsDrawer.swift` 零直接 `.glassEffect(` 调用（悬浮条统一走 `.piGlassSurface`）；
     6. `PiCode/Info.plist` 配置 `NSAllowsLocalNetworking` 与 `NSAllowsArbitraryLoadsInWebContent`（且不设置全局 `NSAllowsArbitraryLoads`）；
     7. `PiCode/Models/BrowserModels.swift` 保持零第三方 SPM import；
     8. `BrowserSessionManager.swift` 包含 `migrate(from:` 与 `stopAll()` 并由 `AppState` / `PiCodeAppDelegate` 调用。
2. **宿主 XCTest（`PiCodeTests/Stage5Tests.swift`）：**
   - `AppSceneRouter` 四场景路由（`main` / `settings` / `sidecar` / `browser`）；
   - `BrowserSessionManager` 创建、按 session 查询、ephemeral key 迁移、关闭销毁；
   - `Inspector` ↔ `BrowserWindowScene` 弹出与收回时，底层 `ObjectIdentifier(tab.webView)` 100% 一致（零重载验证）；
   - `PiSessionController.injectComposerAttachment` 与 Undo 闭包正确增删附件；
   - `AppState.openWebURL` 遵循 `PreferencesStore.browserLinkRoutingPolicy`；
   - `BrowserViewportPreset` 宽度缩放计算与 `AppState.maxInspectorWidth` 浏览器动态上限协商；
   - `ReviewAnnotation` `.browser` 来源的入池、格式化与 `jumpToAnnotation` 导航。
3. **回归守卫：** 全量通过既有 `run-stage2-core.sh`、`run-stage3-core.sh`、`run-stage4-core.sh`、`run-localization.sh`、`verify-localization.py` 与 Debug/Release 构建。
