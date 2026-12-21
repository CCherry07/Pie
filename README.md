<img src="assets/icon.png" height="96" width="96" />

# PiCode

**A native macOS 27 interface for [`pi-rs`](https://github.com/pi-rs-community/pi-rs) (Pi).**

PiCode keeps `pi-rs` as the authoritative coding-agent runtime and gives it a focused native macOS Liquid Glass workbench for long-running coding sessions: isolated Git worktrees, hidden-ref turn file checkpoints, multi-view diff & PR review, embedded PTY terminal, developer browser preview, universal 6-surface annotations, and a full-capability Sidecar companion chat.

![PiCode showing a project sidebar, coding conversation, and source-file inspector](assets/screenshot.png)

> [!IMPORTANT]
> PiCode is a native client for `pi-rs`, not a fork or replacement. It launches your installed `pi` executable (`pi --mode rpc`), uses its native v4 JSONL session store and provider credentials directly, and keeps extensible `AgentRuntime` seams for future harnesses.

## Highlights

- **First-class `pi-rs` integration** — native v4 JSONL session indexing, `flock()` project trust sync, spend budget dashboard (`budget.db`), MCP / Skills / Plugins / Providers management, and zero competing session state.
- **Native macOS 27 experience** — SwiftUI / AppKit Liquid Glass navigation and floating controls, opaque high-contrast reading surfaces, 120Hz GPU-composited transcript, MenuBarExtra status popover, global shortcuts, and full English / 简体中文 switching.
- **Isolated Git Worktrees & Turn Checkpoints** — spin up per-session Git worktrees (`Local` or `Isolated Worktree`) grouped cleanly under their parent repository, capture zero-pollution hidden Git-ref file checkpoints before/after every turn with one-click Undo restore, and sync open editor buffers automatically.
- **Multi-view Diff, Commit & Pull Requests** — review `Session`, `Uncommitted` (Working Tree / Staged), `Branch vs Base`, and `Commits` diffs in Unified or Split view with hunk Stage/Unstage/Revert, inline Commit / Push / `gh` PR creation & CI checks, `Work on PR` worktrees, and `#` PR/Issue mentions in the Composer.
- **Universal Annotations & Sidecar Chat** — select text across Diff, Code Editor, Transcript, Tool Output, PTY Terminal, or the built-in WKWebView Developer Browser to annotate or route questions straight to a full-capability Sidecar thread (docked tab, floating glass panel, or standalone companion window).
- **Full run control** — TextKit 2 (`STTextView`) composer with `/command`, `@file`, and `#PR/Issue` completion, smart paste folding, stepped reasoning slider, context chips, attachments, steering, queued follow-ups, and stop.
- **Local-first state** — `pi-rs` owns messages, sessions, and credentials; PiCode stores only interface state such as pins, drafts, and layout preferences.

## Runtime

| Runtime | Command | Transport | Notes |
| --- | --- | --- | --- |
| **Pi (`pi-rs`)** | `pi` | `pi --mode rpc` (v4 JSONL) | Full feature set: session tree, fork, compaction, extension dialogs, skills, MCP, subagents, spend budget |

PiCode retains the `AgentRuntime` / `HarnessDescriptor` / `AgentRuntimeFactory` extension seam so additional runtimes (such as an ACP client adapter) can be added without modifying session UI. See [SESSION_STORAGE.md](SESSION_STORAGE.md) for how sessions are discovered and resumed.

## Requirements

- macOS 27.0 or later (Xcode 27 / Swift 6.0 to build from source)
- [`pi-rs`](https://github.com/pi-rs-community/pi-rs) (`@pi-rs/cli`) installed and available on your login shell's `PATH`
- Optional: GitHub CLI (`gh`) signed in via `gh auth login` for Pull Request, CI check, and `#` PR/Issue mention workflows

PiCode looks for `pi` through your login shell and common installation locations. Settings → Pi shows installation status, offers install commands (`npm`, `bun`) that run through your login shell only when clicked, and checks for updates. Nothing is installed or changed automatically.

For example, install `@pi-rs/cli` with:

```sh
npm install --global @pi-rs/cli
```

```sh
bun install -g @pi-rs/cli
```

Configure at least one provider using the harness's normal authentication flow before starting a chat (for example `opencode auth login`, or signing in to Claude Code or Codex). PiCode can also manage API-key credentials and custom providers from Settings when you explicitly ask it to; those changes are written to the harness's documented configuration files, not a PiCode copy.

## Build and run

1. Open `PiCode.xcodeproj` in Xcode.
2. Select the **PiCode** scheme and **My Mac** as the destination.
3. Build and run with `⌘R`.
4. Choose **New chat**, select a project folder, then pick its harness, provider, and model in the new-project sheet. Resolve the harness's trust prompt if one appears.

PiCode starts one harness process for each active session and uses the selected project as that process's working directory.

## How it works

```text
SwiftUI views
    ↕
PiCode state and services
    ↕ typed commands and events
AgentRuntime adapter (`PiRPCClient` · extensible via `AgentRuntimeFactory`)
    ↕ stdin/stdout JSON (`pi --mode rpc`)
harness process
    ↕
providers · agent loop · tools · sessions · extensions
```

The ownership boundary is deliberate:

| Owner | Data and behavior |
| --- | --- |
| **Harness** | Messages, agent state, models, thinking levels, queues, compaction, retries, session history, extensions, and authentication |
| **PiCode** | Recent projects and per-project harness choice, pins, drafts, a rebuildable session metadata catalog, transcript position, window layout, and UI preferences |
| **Git** | Working-tree status and diffs |
| **Harness / Keychain** | Provider secrets and OAuth tokens |

This keeps terminal and desktop sessions compatible and avoids creating a second source of truth for harness data. Each adapter in `PiCode/Harness/Adapters` keeps its harness's wire format out of the rest of the app.

## Useful shortcuts

| Action | Shortcut |
| --- | --- |
| New session | `⌘N` |
| Open project folder | `⇧⌘O` |
| Focus composer | `⌘L` |
| Stop the agent | `⌘.` |
| Compact context | `⌘K` |
| Toggle inspector | `⌥⌘I` |
| Toggle sidebar | `⌃⌘S` |
| Toggle terminal panel | <kbd>Control</kbd> + <kbd>`</kbd> |
| Export session as HTML | `⇧⌘E` |

In the composer, `Return` sends and `Shift+Return` inserts a newline by default. While Pi is working, you can steer the current turn or queue a follow-up; the Agent menu exposes both choices explicitly.

## Extensions and packages

For Pi-family harnesses, PiCode supports the extension interactions exposed by Pi's RPC mode, including commands, notifications, status, widgets, and native select, confirm, input, and editor dialogs.

Some extension APIs require Pi's terminal UI and cannot be reproduced through RPC, such as arbitrary custom TUI components, header or footer replacement, custom editors, and TUI theme control. PiCode keeps the session usable, identifies the compatibility limitation, and lets you continue in Terminal where practical.

Pi packages and extensions can execute arbitrary code with the permissions of your macOS account. Review their source before installing them. PiCode delegates package installation and removal to your own Pi installation so the GUI and terminal see the same environment.

## Security and privacy

Harnesses run locally with the permissions of the user who launched them. Project trust controls whether project-local configuration and executable extensions are loaded; **it is not a sandbox** and does not restrict ordinary tool calls made by the model.

PiCode does not require an account of its own and does not mirror harness sessions or credentials into a separate database. Diagnostic RPC payload capture is off by default and, when enabled for troubleshooting, is retained in memory rather than written to disk.

Use a container or another operating-system isolation mechanism for untrusted or unmonitored work.

## Project status

PiCode is under active development. The first production release is defined by end-to-end session reliability, faithful Pi behavior, safe review flows, and complete keyboard and accessibility support.

See [IMPLEMENTATION.md](IMPLEMENTATION.md) for the full product specification, architecture, compatibility boundary, delivery plan, and definition of done.

## Design principles

1. **Conversation first.** The current task and its state dominate the window.
2. **Progressive disclosure.** Common controls stay visible; advanced controls live in menus, search, and the inspector.
3. **Every agent action is legible.** Tool calls, output, errors, retries, compaction, queued messages, and file changes have explicit states.
4. **The harness remains authoritative.** PiCode reflects runtime commands and events instead of inventing competing client state.
5. **Safe by clarity.** The app shows the working directory and trust state without presenting trust as sandboxing.
6. **Local first.** Sessions and credentials remain where Pi owns them.
