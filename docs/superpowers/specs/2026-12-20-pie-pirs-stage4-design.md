# Pie Stage 4 Design: Universal Text Annotations & Floating macOS 27 Sidecar Chat

**Date:** 2026-12-20
**Status:** Approved
**Target Platform:** macOS 27+ (SwiftUI / AppKit, Liquid Glass, Swift 6)
**Base Commit:** `14130b0` (`main`, post-Stage 3 + Diff/Review Annotations macOS 27 upgrade)
**Working Branch:** `feat/pirs-workbench-stage4`

---

## 1. Mission & Product Vision

Extend Pie's Diff review annotations into a **workspace-wide annotation and dual-channel AI conversation workflow**:

1. **Annotate Any Text Surface:** Users can select text anywhere in Pie — **Diff viewer**, **Code Editor**, **Conversation Transcript (Markdown)**, **Tool Artifacts**, or **Embedded Terminal** — and trigger an annotation or direct AI question via three non-intrusive channels (a non-activating floating macOS 27 Liquid Glass selection pill, context-smart `⌘L` / `⌘⇧L` shortcuts, or right-click context menu).
2. **Dual Routing (Main Chat vs. Sidecar Chat):** Every annotation or pending annotation batch can be routed either to **Main Chat** (when steering the primary implementation task) or to **Sidecar Chat** (when investigating side questions, debugging errors, or exploring alternatives without polluting the main session's context budget).
3. **Full-Parity Floating macOS 27 Liquid Glass Sidecar Chat:** Sidecar is a **full-capability chat panel** backed by its own `PiSessionController` and the same `SessionView` (`ConversationView` + `ComposerView` + tools + streaming + model/thinking selection + slash commands + `@file` mentions + attachments + queue/abort + trust gate). It floats inside the main workspace as a draggable/resizable macOS 27 Liquid Glass panel AND pops out seamlessly into a standalone companion window (multi-monitor + optional Always-on-Top) with zero process restart.
4. **Per-Main-Session Bound Lifecycle:** Each main session owns a dedicated, persistent Sidecar session isolated under `<agent>/sidecar-sessions/` (via `pi-rs --session-dir`) so it never clutters the left sidebar list, survives app restarts, supports one-click **Reset**, **Promote to Regular Session**, and **Send Conclusion Back to Main**.

---

## 2. Locked Product Decisions

| Decision | Choice |
|---|---|
| Baseline | Stage 3 + Diff/Review Annotations macOS 27 merged cleanly to `main` (`14130b0`); Stage 4 built on `feat/pirs-workbench-stage4` |
| Sidecar presentation | **In-window floating macOS 27 Liquid Glass panel** + **one-click pop-out to standalone companion window** (supports dragging to secondary displays & Always-on-Top) |
| Sidecar capabilities | **Full parity with Main Chat** (same `SessionView` / `ComposerView` / `PiSessionController`, full tool access, model & thinking picker, streaming, queue, abort) |
| Sidecar lifecycle & ownership | **Bound per main session**, hidden from left sidebar session list by default; supports **Reset/Clear**, **Promote to Regular Session**, and **Send Conclusion to Main** |
| Selection trigger channels | **Three channels**: (1) ~150ms dwell floating non-activating macOS 27 Liquid Glass selection pill (toggleable in Settings, default on), (2) `⌘L` / `⌘⇧L` shortcuts, (3) right-click context menus |

---

## 3. Architecture Overview

### 3.1 System Topology

```
┌──────────────────────────────────────────────────────────────────────────┐
│  Text Surfaces (5)                                                       │
│  ┌────────┐ ┌────────────┐ ┌──────────┐ ┌───────────┐ ┌───────────────┐ │
│  │  Diff  │ │CodeEditor  │ │Transcript│ │ToolOutput │ │ PTY Terminal  │ │
│  └───┬────┘ └─────┬──────┘ └────┬─────┘ └─────┬─────┘ └───────┬───────┘ │
│      └────────────┴─────────────┴─────────────┴───────────────┘         │
│                                 │                                        │
│                    TextSelectionCaptureService                           │
│           (Tier 1 Structured + Tier 2 Responder Probe)                   │
│                                 │                                        │
│        ┌────────────────────────┼────────────────────────┐               │
│        ▼                        ▼                        ▼               │
│  Floating Glass Pill      ⌘L / ⌘⇧L Shortcuts       Context Menus         │
│  (SelectionActionPanel)                                                  │
│        └────────────────────────┼────────────────────────┘               │
│                                 ▼                                        │
│                    QuickAnnotationPopover (optional note)                │
│                                 │                                        │
│                    ReviewAnnotation Pool (per main session)              │
│                        ┌────────┴────────┐                               │
│                        ▼                 ▼                               │
│                  Main Chat          Sidecar Chat                         │
│            (PiSessionController)  (PiSessionController)                  │
│            <agent>/sessions/      <agent>/sidecar-sessions/              │
│                                   ├── In-Window Liquid Glass Panel       │
│                                   └── Pop-Out Companion Window           │
│                                           │                              │
│                                           └── Send Conclusion / Promote  │
└──────────────────────────────────────────────────────────────────────────┘
```

### 3.2 Key Architectural Principles

1. **Zero Chat Duplication:** Main Chat and Sidecar Chat render through the exact same `SessionView` + `ConversationView` + `ComposerView` stack. The 3 existing global assumptions in `SessionView`/`ComposerView`/`ConversationScrollUtils` are refactored to controller-scoped state.
2. **True Pi v4 Isolation via `--session-dir`:** `pi-rs` natively supports `--session-dir <dir>` (`apps/pi-cli/src/cli/args.rs:88`). Sidecar sessions persist cleanly under `PiPaths.sidecarSessionsDirectory` (`<agent>/sidecar-sessions/<project-bucket>/`), keeping `SessionIndex` (`<agent>/sessions/`) 100% pure with zero sidebar filtering hacks.
3. **Zero-Restart Pop-Out / Dock:** Both the in-window floating overlay and the standalone `SidecarWindowScene` render the exact same live `PiSessionController` reference managed by `AppState`. Toggling docked vs. popped-out never interrupts a streaming turn or restarts `pi --mode rpc`.
4. **Strict Anti-Glass & Reduce Transparency Discipline:** All floating panels, selection pills, and popovers route through `.piGlassSurface(...)` (SwiftUI) or `NSGlassEffectView` with live `accessibilityDisplayOptionsDidChangeNotification` fallback (AppKit). High-density reading regions inside Sidecar (the transcript scroll canvas) remain opaque `AppTheme.background` for crisp readability.
5. **No New External Dependencies:** Zero new SPM packages. Uses pure macOS 27 SwiftUI + AppKit (`NSPanel`, `NSGlassEffectView`, `GlassEffectContainer`, `.safeAreaBar`) and existing `CodeEditSourceEditor` / `SwiftTerm` / `Textual` APIs.

---

## 4. Detailed Design

### 4.1 Unified Annotation Model (`PiCode/Models/ReviewAnnotation.swift`)

Replace the Diff-only `DiffReviewComment` with a clean, strongly-typed `ReviewAnnotation` (updating all in-workspace callers and tests in the same change — no compatibility aliases or dual models):

```swift
enum AnnotationSource: Equatable, Hashable, Sendable, Codable {
    case diff(filePath: String, diffSource: DiffSource, side: DiffLineSide, lineRange: ClosedRange<Int>)
    case file(filePath: String, lineRange: ClosedRange<Int>)
    case transcript(messageID: String, role: TranscriptRole, label: String?)
    case toolOutput(itemID: String, toolName: String)
    case terminal(workingDirectory: String?)
    case selection(surfaceLabel: String)
}

enum AnnotationRouteTarget: String, Sendable {
    case main
    case sidecar
}

struct ReviewAnnotation: Identifiable, Equatable, Sendable {
    let id: UUID
    let source: AnnotationSource
    /// Concise single-line anchor preview (capped to 120 chars).
    let linePreview: String
    /// Normalized multi-line quoted text/code (capped to 40 lines / 2,400 chars).
    let quote: String?
    /// Optional user note (empty when sent directly as a raw quote via "Ask Sidecar" / "Send to Main").
    var body: String
    let createdAt: Date
}
```

**Diff Compatibility & Continuity:**
- `DiffReviewView` filters `controller.reviewAnnotations` where `source` matches `.diff(filePath: normalizedPath, diffSource: source, ...)` for inline anchored/stale partitioning — preserving 100% of existing inline card anchoring, hover line highlighting, and unanchored stale-comment warnings.
- `ReviewAnnotationFormatter.format(_:)` emits clean, structured Markdown grouped by source:
  - `.diff` / `.file` → file path + `L42–48` + fenced code quote + user note
  - `.transcript` → `From Assistant reply:` / `From User message:` + blockquote + user note
  - `.toolOutput` → `From Tool (<toolName>):` + fenced snippet + user note
  - `.terminal` → `From Terminal (<dir>):` + fenced snippet + user note
- `PiSessionController` owns:
  - `private(set) var reviewAnnotations: [ReviewAnnotation]`
  - `addAnnotation(...)`, `updateAnnotation(id:body:)`, `deleteAnnotation(id:)`
  - `consumeAnnotations(to targetController: PiSessionController) -> Int` + `undoLastConsumedAnnotations()` (supporting routing the whole pool to **either** Main Chat or Sidecar Chat with full Undo toast!).

---

### 4.2 Universal Text Selection Capture (`PiCode/Features/Annotations/`)

#### 4.2.1 `TextSelectionSnapshot` & `AnnotationSurfaceRegistry`

```swift
struct TextSelectionSnapshot: Equatable, Sendable {
    let source: AnnotationSource
    let selectedText: String
    /// Screen-space bounding rectangle near the selection endpoint for anchoring
    /// the floating selection pill and quick-annotation popover.
    let screenRect: CGRect
    /// Window owning the selection, used to ignore clicks in other windows or panels.
    let windowNumber: Int
}
```

Every text-bearing surface registers its live frame and semantic provenance in a lightweight `@MainActor AnnotationSurfaceRegistry` (via an unobtrusive `.annotationSurface(...)` modifier), while specialized AppKit-backed editors register Tier 1 structured probes:

| Surface | Tier | Capture Mechanism | Extracted Metadata |
|---|---|---|---|
| **Diff Viewer** (`DiffReviewView`) | Tier 1 | Existing `DiffDragSelection` + `DiffSelectionRangeAnchor` + `DiffRowFrameTracker` | Exact `filePath`, `diffSource`, `side`, `lineRange`, exact UTF-16 selected text, window rect |
| **Code Editor** (`CodeEditorTabView`) | Tier 1 | `CodeEditorCoordinator` reads `controller.textView.selectionManager.textSelections` & `controller.cursorPositions` | Exact `canonicalPath` (normalized relative), 1-based `startLine...endLine`, exact substring, bounding rect from `textView` |
| **Embedded Terminal** (`PTYTerminalView`) | Tier 1 | `PiTerminalView.selectionActive` + `getSelection()` (verified in SwiftTerm `AppleTerminalView.swift:3509-3517`) | Current PTY working directory, exact selected terminal text, mouse-up screen rect |
| **Transcript / Markdown** (`ConversationView` / `MarkdownView` / `Textual`) | Tier 2 | Mouse-up / shortcut probe: reads `NSTextView` directly if responder is `NSTextView`, else performs an **atomic pasteboard-preserving responder copy** (`NSPasteboard.general` snapshot → `NSApp.sendAction(#selector(NSText.copy(_:)))` → read string → restore original pasteboard items in < 1ms). Maps responder/mouse point against `AnnotationSurfaceRegistry` | `messageID`, `role` (`.user`/`.assistant`), optional turn label, exact selected text, mouse-up screen rect |
| **Tool Artifacts** (`InspectorToolArtifactView`, `CodeViewer`, `DiffView`) | Tier 2 | Same Tier 2 responder probe matched against `AnnotationSurfaceRegistry` tag `.toolOutput(itemID:toolName:)` | `itemID`, `toolName`, exact selected text, mouse-up screen rect |

**Exclusions (Never Trigger Floating Pill):**
- Text selections inside `ComposerTextView` (Main or Sidecar prompt editor), `DiffCommentNSTextView`, `DiffFindBarView`, Settings text fields, or sheet inputs MUST NEVER trigger the floating selection pill (checked via responder class/tag exclusion).
- Empty or whitespace-only selections (`selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty`) are ignored.

#### 4.2.2 Three Trigger Channels

1. **Floating Non-Activating macOS 27 Liquid Glass Selection Pill (`SelectionActionPanelController`)**
   - AppKit `NSPanel` with `[.nonactivatingPanel, .borderless]`, `isFloatingPanel = true`, `hidesOnDeactivate = true`, `canBecomeKey = false`, `canBecomeMain = false`.
   - Backed by `NSGlassEffectView` (`style = .regular`, capsule corner radius, live `accessibilityDisplayOptionsDidChangeNotification` solid fallback — exact same proven pattern as `ComposerCompletionPanelController`).
   - **Dwell & Anti-Annoyance Policy:**
     - Triggers only after a pointer drag-release or double/triple-click selection completes (`mouseUp`), after a `150ms` dwell timer.
     - Instantly dismissed on any `keyDown` (so `⌘C` copy is 100% uninterrupted), scroll wheel event, window resign, clicking outside, or clearing selection.
     - Toggleable via `PreferencesStore.showSelectionActionPill` (default `true`, exposed in **Settings → General**).
   - **Pill Actions (compact horizontal macOS 27 glass capsule):**
     - `Annotate` (`批注`) — opens `QuickAnnotationPopover` anchored at `screenRect`
     - `Ask Sidecar` (`问旁路`) — opens/focuses Sidecar Chat with selection attached cleanly
     - `Main` (`主对话`) — attaches selection to Main Chat Composer and focuses Main Composer
   - Positioned automatically above or below `screenRect`, clamped within the owning screen's `visibleFrame`.

2. **Keyboard Shortcuts (Zero Collision with Existing Shortcuts)**
   - **`⌘L` (Context-Smart):**
     - If an eligible text selection is currently active on any of the 5 surfaces → opens `QuickAnnotationPopover` for that selection.
     - Otherwise → executes existing `Focus Main Composer` behavior (preserving 100% muscle memory).
   - **`⌘⇧L` (Context-Smart):**
     - If an eligible text selection is active → opens/focuses Sidecar Chat with that selection attached.
     - Otherwise → toggles/focuses Sidecar Chat.
   - **`⌘⌥L`:** Always toggles Sidecar Chat visibility (parallels `⌘⌥I` Toggle Inspector).

3. **Right-Click Context Menus**
   - Unified menu items added cleanly to `DiffReviewView`, `CodeEditorTabView` (`menu(for:)` override / coordinator hook), `PTYTerminalView` (`PiTerminalView.menu(for:)`), `ConversationMessageRow`, and `InspectorToolArtifactView`:
     - `Annotate Selection…`
     - `Ask Sidecar`
     - `Quote in Main Chat`

#### 4.2.3 Quick Annotation Popover (`QuickAnnotationPopoverController`)

For non-Diff surfaces (Code Editor, Transcript, Tool Output, Terminal), clicking `Annotate` or pressing `⌘L` with a selection opens a compact **macOS 27 Liquid Glass floating annotation panel** anchored near `screenRect` (while Diff continues to open its inline `DiffCommentComposer` right below the selected diff line, now enhanced with a direct `Ask Sidecar` route option too!):
- Shows semantic source badge (file icon + `File.swift · L42–58`, `Assistant`, `Tool · bash`, or `Terminal`).
- Shows a 3-line quoted snippet preview with subtle leading accent bar.
- Auto-growing IME-safe note input (`DiffCommentTextView` reused!).
- Compact footer actions:
  - `Add to Pool` (`⌘↩`) — saves to session's global `reviewAnnotations` pool and dismisses.
  - `Ask Sidecar` — sends quote + note straight to Sidecar Chat.
  - `Main` — inserts quote + note straight into Main Chat Composer.
  - `Cancel` (`Esc`).

---

### 4.3 Global Pending Annotation Tray & Dual Routing

To make multi-surface annotations cohesive across the entire app:

1. **In `DiffReviewView`:** The existing bottom `commentPoolArea` (macOS 27 dual-layer `GlassEffectContainer`) upgrades seamlessly to `controller.reviewAnnotations`:
   - Clicking a queue item jumps to its exact origin:
     - `.diff` → opens/scrolls diff tab
     - `.file` → opens `CodeEditorTabView` at `lineRange.lowerBound`
     - `.toolOutput` → opens `.tool(itemId:)` inspector tab
     - `.transcript` → scrolls Main `ConversationView` to `messageID`
     - `.terminal` → opens & focuses the embedded Terminal panel
   - Action pills on the bottom pool capsule: `Clear`, secondary `Sidecar` pill (routes entire batch to Sidecar), and primary `Insert into Main` pill (routes entire batch to Main Composer).
2. **In Main `ComposerView` Detached Tray:** Whenever `controller.reviewAnnotations` is non-empty (even when Inspector is closed or showing a non-Diff tab!), the detached glass tray above Main Composer displays a compact single-line **Pending Annotations Strip** (`3 annotations ready` → click to expand queue preview / jump / delete, `Sidecar`, `Insert`).
3. **Structured Quote Insertion (Both Main & Sidecar):** Sending a single selection directly via `Ask Sidecar` or `Send to Main` (without an annotation note) inserts a clean, readable Markdown quote block into the target controller's Composer (leaving the cursor right below so the user can type their question and hit Enter — never auto-sending unexpectedly!). Sending with a note pre-populates quote + note cleanly and focuses the target Composer (or sends immediately when user clicks `Send` inside Quick Annotation).

---

### 4.4 Full-Parity Sidecar Chat Architecture

#### 4.4.1 Decoupling `SessionView` & `ComposerView` for Dual Simultaneous Instances

Audit confirmed only **4 small global couplings** prevent two full `SessionView` instances (Main + Sidecar) from coexisting cleanly:

1. **Per-Controller Opening Flag:** Add `var isOpeningSession: Bool = false` on `PiSessionController` (or pass `isOpeningSession: Bool` into `SessionView` / `ConversationView`) instead of comparing `state.sessionOpeningKey == state.selectedSessionKey`.
2. **Per-Controller Composer Insertion:** Move `composerInsertion: String?` from window-global `AppState.composerInsertion` onto `PiSessionController` (with a convenience `state.insertIntoMainComposer(_:)` / `state.insertIntoSidecarComposer(_:)` helper), so inserting a file `@path` or quote targets the exact intended Composer!
3. **Independent Focus Ticks:** Track `mainComposerFocusTick` and `sidecarComposerFocusTick` independently so focusing Sidecar never steals Main focus and vice versa.
4. **Compact Presentation Trait (`SessionPresentationRole: .main | .sidecar`):**
   - `SessionView` accepts `role: SessionPresentationRole = .main`.
   - When `role == .sidecar`:
     - Uses a compact, focused Sidecar empty-state hero ("Ask Sidecar anything about this workspace or selection") instead of Main's full-screen `BuildPromptHero`.
     - Tightens horizontal column padding (`ConversationLayout` adapts smoothly to 360–540pt widths).
     - Clicking file links (`picode://file?path=...`) or tool cards in Sidecar still opens them in the Main workspace's Inspector seamlessly!

#### 4.4.2 Per-Main-Session Isolation & Persistence (`SidecarSessionStore`)

1. **`PiPaths.sidecarSessionsDirectory`:**
   - Resolves to `PiPaths.agentDirectory.appendingPathComponent("sidecar-sessions")` (sibling of `PiPaths.sessionsDirectory`, honoring `PI_AGENT_DIR`!).
   - Per-project bucket directory uses the same canonical workspace naming convention as `pi-rs`, kept completely outside `SessionIndex.sessionDirectories()` so Sidecar chats NEVER appear in the left sidebar session list.
2. **`HarnessLaunch` `--session-dir` Support:**
   - Add `sessionDirectory: String? = nil` to `AgentRuntimeContext`, `AgentRuntimeFactory.make(...)`, `HarnessLaunch.arguments(...)`, and `PiSessionController.init(...)`.
   - When `sessionFile == nil`, `let sessionDirectory`, and `descriptor.id == .pi`: pass `["--session-dir", sessionDirectory]` to `pi --mode rpc`.
   - When resuming an existing bound sidecar session (`sessionFile != nil`): pass `["--session", sessionFile]` directly as usual.
   - Non-`pi` harnesses gracefully fall back to in-memory/standard launch while still hidden via Sidecar binding registry.
3. **`SidecarSessionStore` (`PiCode/Services/SidecarSessionStore.swift`):**
   - Persists lightweight JSON map at `<Application Support>/PiCode/sidecar-bindings.json` (injectable URL for tests):
     ```swift
     struct SidecarBinding: Codable, Equatable, Sendable {
         var sidecarSessionFile: String?
         var includeMainContextSummary: Bool
         var updatedAt: Date
     }
     ```
   - Keyed by parent main session `controllerKey`.
   - **Key Migration:** When an unsaved main session (`new:<projectPath>`) materializes its `.jsonl` on disk (`sessionFile` transitions from `nil` → path), `AppState` automatically migrates the active sidecar controller & binding from the ephemeral key to the persistent key.
   - **Lazy Startup:** A sidecar `PiSessionController` is ONLY spawned when the user opens Sidecar or sends an annotation/selection to Sidecar — zero idle process overhead when Sidecar isn't used!
   - **Process Budget & Teardown:** Sidecar controllers respect `stopAllSessions()` on app quit and cleanly stop when the parent main session is deleted.

#### 4.4.3 Sidecar Lifecycle & Main-Chat Interop Actions

1. **Linked Main Context (`Context: Linked` / `Standalone` toggle in Sidecar header):**
   - Default: `Linked` (`includeMainContextSummary = true`).
   - When sending the **first message** in a fresh Sidecar session while `Linked` is on (or when clicking `Sync main context`), Pie builds a concise, bounded context block (`SidecarContextBuilder`: project name, git branch, active Inspector file/diff path, and up to last 3 main user/assistant turn summaries capped at ~2,000 chars) and prepends it cleanly to the outgoing Sidecar prompt (or shows it as an inspectable collapsible context chip in Sidecar's Composer tray so the user always sees what's shared!).
   - Main session history is NEVER mutated by Sidecar.
2. **Send Conclusion to Main (`送回主对话`):**
   - Header button (and per-response footer button on Sidecar assistant messages).
   - Formats the latest (or selected) Sidecar assistant response concisely (`From Sidecar:\n\n<response>`), inserts into Main Composer (never auto-sending!), focuses Main Composer, and shows an Undo toast (`Inserted Sidecar conclusion into main composer`).
3. **Promote to Regular Session (`转为正式会话`):**
   - Disabled when Sidecar has no persisted `.jsonl` yet.
   - Stops the sidecar RPC process, ensures target project bucket exists under `PiPaths.sessionsDirectory`, copies/moves the Pi v4 `.jsonl` file cleanly into `PiPaths.sessionsDirectory/<bucket>/`, removes the sidecar binding, refreshes `SessionIndex`, and opens the promoted session in Main Chat!
4. **Reset / New Sidecar (`清空重开`):**
   - Stops the current sidecar controller, detaches & removes the binding (and removes the old sidecar `.jsonl` file from `<agent>/sidecar-sessions/`), and spins up a clean blank sidecar controller bound to the current main session.

---

### 4.5 Dual Presentation: In-Window Floating Liquid Glass Panel & Pop-Out Companion Window

#### 4.5.1 State Model (`AppState`)

```swift
enum SidecarPresentation: Equatable, Sendable {
    case hidden
    case dockedFloating   // In-window draggable/resizable macOS 27 Liquid Glass panel
    case poppedOutWindow  // Standalone companion Window (SidecarWindowScene)
}
```

- `var sidecarPresentation: SidecarPresentation = .hidden`
- `var isSidecarAlwaysOnTop: Bool = false` (persisted in `PreferencesStore`)
- `var sidecarPanelSize: CGSize = CGSize(width: 430, height: 560)` (clamped to window bounds)
- `var sidecarPanelOffset: CGSize = .zero` (drag offset relative to bottom-trailing anchor, clamped inside main window)
- Switching `.dockedFloating` ↔ `.poppedOutWindow` updates `sidecarPresentation` and calls `sceneRouter.openSidecarWindow()` / `sceneRouter.closeSidecarWindow()` — both views observe the exact same `state.activeSidecarController`!

#### 4.5.2 Mode 1: In-Window Floating macOS 27 Liquid Glass Panel (`SidecarFloatingPanelView`)

Mounted as an overlay inside `RootView`'s detail workspace (above detail content, below `ExtensionDialogHost` and alerts):
- **Outer Shell:** `RoundedRectangle(cornerRadius: 20, style: .continuous)` with macOS 27 Liquid Glass chrome (`.piGlassSurface` header & frame, crisp elevation shadow, Reduce Transparency solid fallback).
- **Readable Transcript Core:** Inside the glass shell, `SessionView(role: .sidecar)` renders its transcript on opaque `AppTheme.background` (with `.scrollEdgeEffectStyle(.soft, for: [.top, .bottom])`) so code blocks, Markdown, and streaming tool calls stay 100% sharp and legible.
- **Draggable Title Strip (`38pt`):**
  - Drag handle / title (`Sidecar` + subtle status dot when streaming + parent session indicator).
  - Compact macOS 27 circular/capsule controls:
    - `Linked` / `Standalone` context toggle pill
    - `Send to Main` circular button (enabled when Sidecar has an assistant reply)
    - `More` menu (`Promote to Main Session`, `Reset Sidecar`)
    - `Pop Out` circular button (`arrow-up-right-01` → transitions to `.poppedOutWindow`)
    - `Close` circular button (`cancel-circle` → `.hidden`)
- **Edge/Corner Resizing:** Clean leading-edge & top-leading corner drag handles (`minWidth: 360, maxWidth: 640`, `minHeight: 380, maxHeight: windowHeight - 80`).
- **Toolbar Entry (`RootView.rootToolbarContent`):**
  - Native macOS 27 toolbar toggle button placed in the trailing semantic capsule alongside Notifications & Inspector (`⌘⌥L`), showing a subtle live indicator dot when the bound Sidecar is streaming in the background or has unread completion!

#### 4.5.3 Mode 2: Standalone Pop-Out Companion Window (`SidecarWindowScene`)

- Registered in `PiCodeApp.swift` as a single-instance scene:
  ```swift
  enum SidecarWindowScene {
      static let id = "sidecar"
  }

  Window("Sidecar", id: SidecarWindowScene.id) {
      if let state {
          SidecarWindowView(state: state)
              .frame(minWidth: 380, idealWidth: 460, minHeight: 420, idealHeight: 620)
              .preferredColorScheme(state.preferences.appearance.colorScheme)
              .environment(\.locale, state.preferences.effectiveLocale)
      } else {
          EmptyView()
      }
  }
  .windowToolbarStyle(.unified)
  .windowResizability(.contentMinSize)
  ```
- Routed via `AppSceneRouter` (`openSidecarWindow()`, `closeSidecarWindow()`, `findSidecarWindow()`), keeping `findMainWindow()` strictly excluding `SidecarWindowScene.id` just like `SettingsWindowScene.id`!
- **Always-on-Top (`Pin`) Toggle:** A tiny `SidecarWindowLevelConfigurator` `NSViewRepresentable` sets `window.level = isAlwaysOnTop ? .floating : .normal` and observes `NSWindow.willCloseNotification` so manually closing the companion window via its red traffic light cleanly sets `state.sidecarPresentation = .hidden` without killing any running Sidecar turn.
- **Dock Back Button (`收回主窗`):** Closes the companion window and restores `.dockedFloating` instantaneously!

---

## 5. Visual Design & macOS 27 Compliance Matrix

| Surface | Material / Geometry | Reduce Transparency Fallback |
|---|---|---|
| Floating Selection Pill (`SelectionActionPanelController`) | AppKit `NSGlassEffectView` (`.regular`), `Capsule()` | Solid `AppTheme.elevated` + `1pt` `AppTheme.cardStroke` + shadow |
| Quick Annotation Popover | `.piGlassSurface(in: RoundedRectangle(cornerRadius: 16))` + concentric `10pt` translucent input well | Solid `AppTheme.elevated` + solid `AppTheme.background` well |
| In-Window Sidecar Panel Shell & Header | `.piGlassSurface(in: RoundedRectangle(cornerRadius: 20))` header/chrome over opaque `AppTheme.background` transcript | Solid `AppTheme.elevated` frame + `AppTheme.cardStroke` + shadow |
| Pop-Out Sidecar Window | Native macOS 27 `Window` + `.windowToolbarStyle(.unified)` + opaque `AppTheme.background` transcript + Liquid Glass floating Composer | Native macOS system Reduce Transparency |
| Global Pending Annotations Tray (Diff + Main Composer) | `GlassEffectContainer(spacing: 6)` + `.piGlassSurface` dual-layer capsules/cards | Solid `AppTheme.elevated` + `AppTheme.cardStroke` |

---

## 6. Settings & Localization

- **Settings → General (`SettingsView.swift`):**
  - Add a compact **Annotations & Sidecar** card/section:
    - Toggle: **Show floating selection actions** (`PreferencesStore.showSelectionActionPill`, default `true`) — "Show a floating action pill when selecting text to annotate or ask Sidecar."
    - Toggle: **Link main session context in Sidecar** (`PreferencesStore.sidecarLinkMainContext`, default `true`) — "Include a brief summary of the active main chat when starting a new Sidecar thread."
    - Toggle: **Keep popped-out Sidecar window on top** (`PreferencesStore.sidecarAlwaysOnTop`, default `false`).
- **Localization (`PiCode/Localizable.xcstrings`):**
  - Every new UI label, tooltip, accessibility string, toast, and menu item ships with full `en` and `zh-Hans` translations, verified by `verify-localization.py` (0 missing keys, 0 format specifier mismatches).

---

## 7. Verification & Architectural Guardrails Strategy

1. **Zero-Dependency Core Tests (`Tools/SmokeTest/Stage4CoreTest.swift` + `run-stage4-core.sh`):**
   - `ReviewAnnotation` normalization, multi-source Markdown formatting (`.diff`, `.file`, `.transcript`, `.toolOutput`, `.terminal`), anchored/stale partitioning.
   - `SidecarSessionStore` persistence, main-key migration (`new:<project>` → persisted `.jsonl` path), reset cleanup, promote path generation.
   - `SidecarContextBuilder` truncation/bounding guarantees & zero main-session mutation.
   - `HarnessLaunch` `--session-dir` argv generation (only when `sessionFile == nil` and `pi` harness; never conflicts with `--session`).
   - Static architectural guardrails:
     - `AppSceneRouter.findMainWindow()` excludes `SidecarWindowScene.id` and `SettingsWindowScene.id`.
     - `SelectionActionPanelController` handles `accessibilityDisplayShouldReduceTransparency`.
     - `SidecarChatView` keeps opaque `AppTheme.background` on its reading surface and has zero direct `.glassEffect(`.
     - `PiPaths.sidecarSessionsDirectory` is outside `PiPaths.sessionsDirectory`.
2. **XCTest Suite (`PiCodeTests/Stage4Tests.swift`):**
   - `AppSceneRouter` routing across all 3 single-instance scenes (`main`, `settings`, `sidecar`).
   - Dual-controller isolation: inserting into Main Composer does not mutate Sidecar Composer (and vice versa).
   - `SidecarPresentation` handoff (`.hidden` → `.dockedFloating` → `.poppedOutWindow` → `.dockedFloating`) preserves identical `ObjectIdentifier(sidecarController)`.
   - `ReviewAnnotation` consumption to Main vs. Sidecar + Undo restoration.
   - `SelectionActionPanelController` non-activating panel flags, clamping inside `visibleFrame`, and Reduce Transparency live swap.
   - Context-smart `⌘L` / `⌘⇧L` dispatch matrix (with active selection vs. without selection).
3. **Full Regression Suite:** All existing Stage 2 (`run-stage2-core.sh`), Stage 3 (`run-stage3-core.sh`), `ComposerTests`, `Stage3Tests`, `TerminalSessionManagerTests`, `verify-localization.py`, Debug & Release builds.

---

## 8. Phased Implementation Plan Summary

1. **Task 1 — Core Models, Sidecar Storage & Launch Seams:** `ReviewAnnotation`, `SidecarSessionStore`, `SidecarContextBuilder`, `PiPaths.sidecarSessionsDirectory`, `HarnessLaunch` `--session-dir`, `PreferencesStore` flags, `SidecarWindowScene` / `AppSceneRouter`, `Stage4CoreTest`.
2. **Task 2 — Dual-Controller Decoupling & AppState Sidecar Lifecycle:** Controller-scoped `SessionView` / `ComposerView` / `ConversationScrollUtils`, per-main-session lazy Sidecar controller management, key migration, reset, promote to regular session, send conclusion to main.
3. **Task 3 — Floating Liquid Glass Sidecar Panel & Pop-Out Companion Window:** `SidecarChatView`, draggable/resizable `SidecarFloatingPanelView` in `RootView`, toolbar toggle with background activity dot, standalone `SidecarWindowScene` with Always-on-Top & zero-restart handoff.
4. **Task 4 — Universal Text Selection Capture & Non-Activating Floating Glass Pill:** `AnnotationSurfaceRegistry`, `TextSelectionCaptureService` (Tier 1 Diff/CodeEditor/Terminal + Tier 2 Transcript/ToolOutput atomic responder probe), `SelectionActionPanelController`.
5. **Task 5 — Quick Annotation Popover, Global Pending Pool & Dual Routing:** `QuickAnnotationPopoverController`, upgraded Diff & Main Composer pending annotation trays with jump-to-source across all 5 surfaces and `Main` / `Sidecar` routing, context menus, smart `⌘L` / `⌘⇧L` / `⌘⌥L`.
6. **Task 6 — Settings UI, Localization, Stage 4 Guardrails & Full Verification:** Settings section, `en`/`zh-Hans` strings, `run-stage4-core.sh`, `Stage4Tests`, full build + regression matrix.
