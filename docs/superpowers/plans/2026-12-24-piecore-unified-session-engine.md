# PieCore Unified Session Engine, Isolated Remote Sidecar & macOS/iOS Remote Workbench Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Unify macOS (`PiCode`) and iOS (`PiCodeIOS`) onto a single `PieCore.PiSessionController` with orthogonal `SessionRuntimeFactory` + `WorkspaceBackend`, upgrade `pi-rs` Remote Gateway for Branch review, deleted-file diff confinement, and isolated `sessionKind: "sidecar"` sessions, deliver full macOS Remote Workbench parity, and retire duplicate iOS session/transcript engines.

**Architecture:** `pi-rs/domains/daemon` adds read-only branch review endpoints, ancestor-safe deleted-file `git_diff` confinement, and `sessionKind: "main" | "sidecar"` isolated storage under `sidecar-sessions/`. `Packages/PieCore` becomes the sole pure-Foundation Swift 6 session engine (unified `JSONValue`/`JSONScanner`, models, `WorkspaceBackend` + `RemoteWorkspaceBackend`, `RemotePiRPCClient`, `PiSessionController` supporting both `.interactive` and `.background` profiles, Transcript builders, `DraftStore`, and `Bundle.module` localization). `PiCode` supplies `LocalMacRuntimeFactory` + `LocalMacWorkspaceBackend` (composed with `RemotePiRPCClient` for local-managed-daemon sync) and wires remote Review, Files, Composer, isolated Sidecar, and Approvals Inbox; `PiCodeIOS` converges onto `PieCore.PiSessionController` and retires `RemoteSessionStore`/`RemoteTranscriptReducer`/`RemoteTranscriptTurns`.

**Tech Stack:** Rust (`tokio`, `axum`, `serde`, `pi-daemon`, `pi-session-jsonl`), Swift 6.0 (`Foundation`, `Observation`, `Synchronization`, `SwiftUI`, `Swift Testing`, `XCTest`), Xcode 27 synchronized groups (`PiCode` macOS 27.0, `PiCodeIOS` iOS 18.0, `PieCore` macOS 15+ / iOS 18+).

**Spec:** `Pie/docs/superpowers/specs/2026-12-24-piecore-unified-session-engine-design.md`

---

## Global Constraints

- `Packages/PieCore/Package.swift`: `swift-tools-version: 6.0`, `platforms: [.macOS(.v15), .iOS(.v18)]`, Swift 6 Strict Concurrency zero warnings, **zero `AppKit` / `UIKit` / `SwiftUI` imports**.
- `Pie` and `pi-rs` Remote Gateway evolve in lockstep: **do not** add legacy-daemon downgrade probing or dual-path fallback code. `WorkspaceCapabilities` gates only local vs. external-remote topology and device authorization `scopes` (`owner` / `approver` / `observer`).
- `JSONValue` must keep explicit-stack `JSONScanner` decoding/serialization on RPC and session-tree paths (never recursive `JSONDecoder` on deeply nested trees).
- External remote sessions (`!workspaceCapabilities.contains(.localFilesystem)`) must **never** call local `FileManager`, local `git`, `ProjectTrustService`, `ProjectFileIndex`, `SharedDocumentStore`, or spawn a local Sidecar `pi` process.
- Local Managed Daemon Sync sessions (`isLocalManagedHost == true`) must compose `RemotePiRPCClient` + `LocalMacWorkspaceBackend` so local Mac IDE editing, Turn Checkpoints, multi-repo Git, Commits/PR, local Terminal, and local Sidecar remain 100% intact.
- Runtime dynamic `en` / `zh-Hans` switching must work across `PieCore`, `PiCode`, and `PiCodeIOS`, passing `Tools/SmokeTest/verify-localization.py` with 0 errors on all three catalogs.
- `pi-rs` commits directly to `main` must pass `cargo clippy -p pi-daemon --tests -- -D warnings` and full `cargo test --workspace` before committing.

## Review Focus

1. **Deleted & untracked files plus traversal in remote `git_diff`**: Requesting `GET /v1/workspaces/:id/git/diff?file=deleted.rs` must return the unified deletion diff (not HTTP 400 from `fs::canonicalize`), `untracked.txt` in `uncommitted` scope must return a synthetic unified diff, and `../escape` or symlink-ancestor paths must still fail closed with HTTP 400 (pinned in **Task 2**).
2. **Isolated `sessionKind: "sidecar"` lifecycle**: Sidecar sessions must never appear in `GET /v1/sessions` or `discover_jsonl_files(&sessions_dir)`, must reopen by `session_id` after idle eviction, must move into `sessions_dir` and appear in `GET /v1/sessions` after `POST /v1/sessions/:id/promote`, and must unlink cleanly on `DELETE /v1/sessions/:id` (pinned in **Task 3**).
3. **Local Managed Daemon Sync non-degradation**: Creating/opening a session on `This Mac (Managed Daemon)` must attach `RemotePiRPCClient` while retaining `.localFilesystem`, `.turnCheckpoints`, `.gitBranchSwitchAndCommits`, and local Sidecar capabilities (pinned in **Task 7 & Task 10**).
4. **`.background` profile pre-takeover watching & inline approvals**: Opening a `.background` session in unified `PiSessionController` must suppress `refreshAll()` `pi-rpc` commands, hydrate from `DaemonSessionSnapshot`, stream `DaemonEvent` deltas/tools/approvals, resolve daemon approvals inline, and transition cleanly to `.interactive` + `refreshAll()` on `takeoverBackgroundSession()` (pinned in **Task 8**).
5. **External remote path-collision isolation & `observer` read-only enforcement**: Opening an external remote session whose `cwd` happens to match an existing local directory on this Mac must never read local files or local git state, and an `observer` device (`!canWriteSession`, `!canWriteGit`) must block prompt send, hunk mutations, commit, and remote Sidecar launch (pinned in **Task 6 & Task 10**).

---

## File Structure

### `pi-rs` (`domains/daemon`)
- Modify: `domains/daemon/src/remote/protocol.rs` — add `GitBranchesResponse`, `GitBranchChangesResponse`, `GitBranchFileChange`, `PromoteSessionResponse`, and `session_kind` / `parent_session_id` fields on `OpenSessionResponse` / `CreateInteractiveSessionRequest`.
- Modify: `domains/daemon/src/remote/workspace_api.rs` — add `resolve_confined_git_path`, synthetic untracked diff support in `git_diff`, `git_branches`, `git_branch_changes`, and `defaultBaseRef` fallback in `git_diff(scope="branch")`.
- Modify: `domains/daemon/src/interactive/mod.rs` — add `SessionKind` (`Main`, `Sidecar`), `sidecar_sessions_dir`, `session_kind` / `parent_session_id` in `CreateInteractiveSessionRequest`, filter sidecar out of `list_unified_sessions`, support `open_session`/`delete_session`/`promote_session` across `sidecar-sessions/`.
- Modify: `domains/daemon/src/remote/mod.rs` — wire routes `GET /v1/workspaces/{workspace_id}/git/branches`, `GET /v1/workspaces/{workspace_id}/git/branch-changes`, `POST /v1/sessions/{session_id}/promote`; update `build_host_info` capabilities list.
- Test: `domains/daemon/tests/integration/daemon_remote_gateway.rs` — integration tests for deleted/untracked diffs, traversal rejection, branch endpoints, and full `sessionKind: "sidecar"` lifecycle.

### `Pie/Packages/PieCore`
- Modify: `Packages/PieCore/Package.swift` — add `defaultLocalization: "en"` and `resources: [.process("Resources")]`.
- Create: `Packages/PieCore/Sources/PieCore/Localization/PieCoreLocalization.swift` & `Packages/PieCore/Sources/PieCore/Resources/Localizable.xcstrings`.
- Move/Unify into `Packages/PieCore/Sources/PieCore/Models/`: `JSONValue.swift`, `JSONScanner.swift`, `RPCModels.swift`, `PiEvent.swift`, `TranscriptItem.swift`, `PermissionModels.swift`, `ExtensionUI.swift`, `ContextBudgetSnapshot.swift`, `CodemodeNestedCall.swift`, `SubagentSession.swift`, `VisualReplyModels.swift`, `PromptContext.swift`, `ReviewAnnotation.swift`, `WorktreeModels.swift`, `GitWorkspaceModels.swift`, `WorkspaceModels.swift`, `DiffReviewModels.swift`, `DiffEnhancementModels.swift`, `SessionTurnDiffModels.swift`, `Project.swift`, `CanonicalPath.swift`.
- Move into `Packages/PieCore/Sources/PieCore/Runtime/`: `HarnessID.swift`, `HarnessCapabilities.swift`, `HarnessDescriptor.swift`, `HarnessInstallation.swift`, `HarnessLaunch.swift`, `AgentRuntime.swift`, `RemotePiRPCClient.swift`, `DraftStore.swift`, `PiDiagnosticsLog.swift`, `PiSessionJSONLDecoder.swift`.
- Create: `Packages/PieCore/Sources/PieCore/Backend/WorkspaceBackend.swift`, `RemoteWorkspaceBackend.swift`, `SessionPreferencesPort.swift`.
- Move into `Packages/PieCore/Sources/PieCore/Session/`: `PiSessionController.swift`, `TranscriptBuilder.swift`, `TranscriptHistoryUtils.swift`, `ConversationTurnModel.swift`, `ProcessFocusNarrator.swift`, `SessionWriteDiffBuilder.swift`.
- Modify: `Packages/PieCore/Sources/PieCore/RemoteProtocolModels.swift`, `RemoteGatewayClient.swift`, `HostModels.swift`, `RemoteConnectionSupervisor.swift`.
- Delete in Task 4 / Task 11: `RemoteJSONValue.swift` (Task 4, replaced by `JSONValue` + `typealias RemoteJSONValue = JSONValue`), `RemoteSessionStore.swift`, `RemoteTranscriptReducer.swift`, `RemoteTranscriptTurns.swift` (Task 11).
- Test: `Packages/PieCore/Tests/PieCoreTests/PieCoreTests.swift` + new focused test files (`JSONScannerTests.swift`, `RemoteWorkspaceBackendTests.swift`, `UnifiedSessionControllerTests.swift`).

### `Pie/PiCode` (macOS) & `Pie/PiCodeIOS` (iOS)
- Create in `PiCode/Services/`: `LocalMacRuntimeFactory.swift`, `LocalMacWorkspaceBackend.swift`.
- Create in `PiCode/Features/Inspector/`: `RemoteFilesTreeView.swift`, `RemoteFilePreviewTab.swift`.
- Create in `PiCode/Features/Sidebar/`: `RemoteApprovalsPopoverView.swift`.
- Modify in `PiCode/`: `AppState.swift`, `SidecarCoordinator.swift`, `SidecarSessionStore.swift`, `InspectorCoordinator.swift`, `InspectorView.swift`, `DiffReviewView.swift`, `TurnDiffReviewView.swift`, `ReviewScopePickers.swift`, `GitCommitPRSheets.swift`, `ComposerView.swift`, `SessionView.swift`, `SidebarRemoteHostsGroup.swift`, `MobilePairingPopoverView.swift`, `RemoteHostsSettingsView.swift`, `PreferencesStore.swift`, `Localization.swift`.
- Create in `PiCodeIOS/Shared/`: `IOSSessionPreferences.swift`.
- Modify in `PiCodeIOS/`: `IOSAppModel.swift`, `IOSConversationView.swift`, `IOSComposerView.swift`, `IOSWorkspaceInspectorSheet.swift`, `IOSSessionsView.swift`, `IOSApprovalsView.swift`, `IOSLocalization.swift`.
- Modify: `Pie/Tools/SmokeTest/verify-localization.py` — add `--piecore` / auto-check for `PieCore` `Localizable.xcstrings`.

---

### Task 1 (Phase 0): Hygiene Baseline Verification & Commit

**Files:**
- Modify (already edited): `Pie/PiCode/Localizable.xcstrings`, `Pie/PiCodeIOS/Localizable.xcstrings`, `Pie/PiCodeIOS/Features/Conversation/IOSComposerView.swift`, `Pie/PiCodeIOSTests/PiCodeIOSTests.swift`
- Commit spec & plan: `Pie/docs/superpowers/specs/2026-12-24-piecore-unified-session-engine-design.md`, `Pie/docs/superpowers/plans/2026-12-24-piecore-unified-session-engine.md`

**Interfaces:**
- Consumes: committed `Pie@523765c` baseline.
- Produces: verified clean green baseline commit in `Pie` with 0 localization errors and 0 Swift 6 concurrency warnings on `PiCodeIOS`.

- [ ] **Step 1: Run `PieCore`, macOS `PiCode`, and iOS `PiCodeIOS` test suites**

Run:
```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie/Packages/PieCore && swift test && \
cd /Users/bytedance/Documents/pi-rs-community/Pie && \
xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -quiet && \
xcodebuild test -project PiCode.xcodeproj -scheme PiCodeIOS -destination 'platform=iOS Simulator,id=976CFF1D-F8BD-48CC-BD60-848C76A9DF8F' -quiet
```
Expected: All three suites PASS, and zero `main actor-isolated` warnings from `IOSComposerView.swift` or `PiCodeIOSTests.swift`.

- [ ] **Step 2: Run localization verification on fresh build outputs**

Run:
```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie && \
python3 Tools/SmokeTest/verify-localization.py && \
IOS_SD=$(ls -td ~/Library/Developer/Xcode/DerivedData/PiCode-*/Build/Intermediates.noindex/PiCode.build/Debug-iphonesimulator/PiCodeIOS.build/Objects-normal/* | head -n 1) && \
python3 Tools/SmokeTest/verify-localization.py --xcstrings PiCodeIOS/Localizable.xcstrings --stringsdata-dir "$IOS_SD"
```
Expected: Both print `OK: ... 0 format specifier mismatches`.

- [ ] **Step 3: Commit baseline hygiene fixes, spec, and implementation plan**

```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie && \
git add PiCode/Localizable.xcstrings PiCodeIOS/Localizable.xcstrings PiCodeIOS/Features/Conversation/IOSComposerView.swift PiCodeIOSTests/PiCodeIOSTests.swift docs/superpowers/specs/2026-12-24-piecore-unified-session-engine-design.md docs/superpowers/plans/2026-12-24-piecore-unified-session-engine.md && \
git commit -m "chore(pie,ios): complete zh-Hans localization, fix Swift 6 actor warnings, and add Plan B spec & plan"
```

---

### Task 2 (Phase 0.5A — `pi-rs`): Remote `git_diff` Deleted/Untracked Fix & Read-Only Branch Review Endpoints

**Files:**
- Modify: `pi-rs/domains/daemon/src/remote/protocol.rs`
- Modify: `pi-rs/domains/daemon/src/remote/workspace_api.rs`
- Modify: `pi-rs/domains/daemon/src/remote/mod.rs`
- Test: `pi-rs/domains/daemon/tests/integration/daemon_remote_gateway.rs`

**Interfaces:**
- Consumes: existing `resolve_allowed_workspace_root`, `require_bearer(RemoteScope::GitRead)`, `GitStatusResponse`, `GitDiffResponse`.
- Produces:
  - `GET /v1/workspaces/{workspace_id}/git/branches` → `GitBranchesResponse { workspaceId, currentBranch, defaultBaseRef, branches }`
  - `GET /v1/workspaces/{workspace_id}/git/branch-changes?base=<ref>` → `GitBranchChangesResponse { workspaceId, baseRef, files: [GitBranchFileChange] }`
  - Fixed `GET /v1/workspaces/{workspace_id}/git/diff` supporting deleted files, synthetic untracked diffs (`scope=uncommitted`), and automatic `defaultBaseRef` fallback when `scope=branch` omits `base`.

- [ ] **Step 1: Write failing integration tests in `domains/daemon/tests/integration/daemon_remote_gateway.rs`**

Add tests pinning Review Focus #1:
- `remote_git_diff_handles_deleted_and_untracked_files_while_rejecting_traversal`: creates a temp git repo with a committed file that is deleted from worktree (`deleted.txt`) and a new untracked file (`untracked.txt`), verifies `GET /v1/workspaces/:id/git/diff?scope=uncommitted&file=deleted.txt` returns 200 with `-` deletion hunk, `file=untracked.txt` returns 200 with synthetic `+++ b/untracked.txt` diff, and `file=../outside.txt` or symlink-escaping path returns 400.
- `remote_git_branches_and_branch_changes_return_default_base_and_stats`: creates a `main` branch commit and a `feat/review` branch commit modifying and adding files, verifies `GET /v1/workspaces/:id/git/branches` returns `currentBranch == "feat/review"`, `defaultBaseRef == "main"`, `branches` containing `"main"` and `"feat/review"`, `GET /v1/workspaces/:id/git/branch-changes` (omitting `base`) returns modified/added files with `additions`/`deletions`, `GET /v1/workspaces/:id/git/diff?scope=branch` (omitting `base`) returns non-empty diff, and `base=--exec` returns 400.

- [ ] **Step 2: Run integration tests to confirm failure**

Run: `cd /Users/bytedance/Documents/pi-rs-community/pi-rs && cargo test -p pi-daemon --test integration remote_git_`
Expected: FAIL (endpoints 404 / deleted file diff returns 400).

- [ ] **Step 3: Add DTOs in `domains/daemon/src/remote/protocol.rs`**

Define `GitBranchesResponse`, `GitBranchFileChange` (`path`, `status`, `original_path`, `additions`, `deletions`), and `GitBranchChangesResponse` with `#[serde(rename_all = "camelCase")]`.

- [ ] **Step 4: Implement confinement fix, untracked synthetic diff, and branch helpers in `domains/daemon/src/remote/workspace_api.rs`**

- Implement `pub fn resolve_confined_git_path(root: &Path, relative: &str) -> Result<String, DaemonError>`: reject empty, leading `-`, absolute paths, and `Component::ParentDir`; walk up to nearest existing ancestor directory and verify `fs::canonicalize(ancestor).starts_with(canonical_root)`; return normalized slash-separated relative path.
- Implement `pub async fn resolve_default_base_ref(root: &Path) -> String`: check `git symbolic-ref --short refs/remotes/origin/HEAD` → local `main` → local `master` → `"HEAD"`.
- Update `git_diff`: use `resolve_confined_git_path` instead of `resolve_confined_path`; when `scope == "branch"` and `base` is `None`/empty, resolve `resolve_default_base_ref(root)`; when `scope == "uncommitted"` and `file` is untracked (`git ls-files --others --exclude-standard -- <rel>`), synthesize standard `diff --git a/<rel> b/<rel>` unified diff capped by `cap`.
- Implement `pub async fn git_branches(workspace_id: &str, root: &Path) -> Result<GitBranchesResponse, DaemonError>` and `pub async fn git_branch_changes(workspace_id: &str, root: &Path, base: Option<&str>) -> Result<GitBranchChangesResponse, DaemonError>` using `git diff --name-status -z <base>...HEAD` + `--numstat -z <base>...HEAD`.

- [ ] **Step 5: Register routes in `domains/daemon/src/remote/mod.rs`**

Register `.route("/v1/workspaces/{workspace_id}/git/branches", get(git_branches_handler))` and `.route("/v1/workspaces/{workspace_id}/git/branch-changes", get(git_branch_changes_handler))` behind `RemoteScope::GitRead`, and include `"git_branch_review"` in `build_host_info`'s `capabilities`.

- [ ] **Step 6: Verify tests & clippy pass**

Run:
```bash
cd /Users/bytedance/Documents/pi-rs-community/pi-rs && \
cargo clippy -p pi-daemon --tests -- -D warnings && \
cargo test -p pi-daemon --test integration daemon_remote_gateway
```
Expected: PASS with 0 warnings.

---

### Task 3 (Phase 0.5B — `pi-rs`): Isolated Remote Sidecar (`sessionKind: "main" | "sidecar"`) & `pi-rs` Commit

**Files:**
- Modify: `pi-rs/domains/daemon/src/interactive/mod.rs`
- Modify: `pi-rs/domains/daemon/src/remote/protocol.rs`
- Modify: `pi-rs/domains/daemon/src/remote/mod.rs`
- Test: `pi-rs/domains/daemon/tests/integration/daemon_remote_gateway.rs`

**Interfaces:**
- Consumes: `InteractiveSessionManager::create_session`, `open_session`, `delete_session`, `list_unified_sessions`, `RemoteScope::SessionWrite`.
- Produces:
  - `SessionKind` (`"main" | "sidecar"`, default `"main"`)
  - `CreateInteractiveSessionRequest { ..., session_kind: SessionKind, parent_session_id: Option<String> }`
  - `InteractiveSessionSnapshot { ..., session_kind: SessionKind, parent_session_id: Option<String> }`
  - `POST /v1/sessions/{session_id}/promote` → `PromoteSessionResponse { sessionId, sessionKind: "main", jsonlPath }`

- [ ] **Step 1: Write failing integration tests in `domains/daemon/tests/integration/daemon_remote_gateway.rs`**

Add test pinning Review Focus #2:
- `remote_isolated_sidecar_lifecycle_isolated_from_main_list_and_promotable`:
  1. `POST /v1/sessions` with `{ cwd, sessionKind: "sidecar", parentSessionId: "main_1" }` returns 200 with `snapshot.sessionKind == "sidecar"` and JSONL path under `sidecar-sessions/`.
  2. `GET /v1/sessions` does **not** include the sidecar session ID.
  3. Subscribing over `WSS /v1/ws` to the sidecar session ID succeeds and streams RPC events; after releasing/evicting the in-memory entry, re-subscribing reopens the sidecar from `sidecar-sessions/`.
  4. `POST /v1/sessions/{sidecar_id}/promote` returns 200 with `sessionKind == "main"`, moves the JSONL into `sessions_dir`, and `GET /v1/sessions` now includes `{sidecar_id}`.
  5. Creating a second sidecar session and calling `DELETE /v1/sessions/{sidecar_id_2}` deletes its `sidecar-sessions/` JSONL and returns `{ deleted: true }`.

- [ ] **Step 2: Run test to verify it fails**

Run: `cd /Users/bytedance/Documents/pi-rs-community/pi-rs && cargo test -p pi-daemon --test integration remote_isolated_sidecar`
Expected: FAIL (`sessionKind` unknown / 404 on `/promote`).

- [ ] **Step 3: Implement `SessionKind`, `sidecar_sessions_dir`, filtering, reopen, delete, and promote in `domains/daemon/src/interactive/mod.rs`**

- Add `pub enum SessionKind { #[default] Main, Sidecar }` (`#[serde(rename_all = "snake_case")]`).
- Add `sidecar_sessions_dir: PathBuf` (`agent_dir.join("daemon").join("sidecar-sessions")`) on `InteractiveSessionManager`.
- In `create_session`: allocate in `sidecar_sessions_dir` when `req.session_kind == SessionKind::Sidecar`, attach metadata `"pi-rs.session-kind": "sidecar"` (and optional `"pi-rs.parent-session-id"`), store `session_kind` + `parent_session_id` on `InteractiveSessionEntry`.
- In `list_unified_sessions`: skip in-memory entries with `session_kind == SessionKind::Sidecar` (disk scan already scans only `self.sessions_dir`).
- In `open_session` and `delete_session`: search `self.sessions_dir` first, then `self.sidecar_sessions_dir`.
- Add `pub async fn promote_sidecar_session(&self, session_id: &str) -> Result<PromoteSessionResult, DaemonError>`: release any live lease cleanly if needed (or update entry's `jsonl_path`/`session_kind` atomically under `open_lock`), move JSONL from `sidecar_sessions_dir` to `self.sessions_dir` (same project bucket), clear/update metadata, and mark `session_kind = SessionKind::Main`.

- [ ] **Step 4: Wire `POST /v1/sessions/{session_id}/promote` and `"isolated_sidecar"` capability in `domains/daemon/src/remote/{protocol.rs,mod.rs}`**

- Add `PromoteSessionResponse` in `protocol.rs`.
- Register `.route("/v1/sessions/{session_id}/promote", post(session_promote_handler))` behind `RemoteScope::SessionWrite` and add `"isolated_sidecar"` to `build_host_info` capabilities.

- [ ] **Step 5: Run clippy and full `pi-rs` workspace tests (mandatory before committing to `main`)**

Run:
```bash
cd /Users/bytedance/Documents/pi-rs-community/pi-rs && \
cargo clippy -p pi-daemon --tests -- -D warnings && \
cargo test --workspace --no-fail-fast
```
Expected: 0 clippy warnings, full workspace test suite green.

- [ ] **Step 6: Commit `pi-rs` Remote Gateway upgrade**

```bash
cd /Users/bytedance/Documents/pi-rs-community/pi-rs && \
git add domains/daemon/src/interactive/mod.rs domains/daemon/src/remote/protocol.rs domains/daemon/src/remote/workspace_api.rs domains/daemon/src/remote/mod.rs domains/daemon/tests/integration/daemon_remote_gateway.rs && \
git commit -m "feat(daemon): add remote git branch review, deleted-file diff fix, and isolated sidecar sessions"
```

---

### Task 4 (Phase 1A — `PieCore`): `PieCoreLocalization` & Unified Explicit-Stack `JSONValue`/`JSONScanner`

**Files:**
- Modify: `Pie/Packages/PieCore/Package.swift`
- Create: `Pie/Packages/PieCore/Sources/PieCore/Localization/PieCoreLocalization.swift`
- Create: `Pie/Packages/PieCore/Sources/PieCore/Resources/Localizable.xcstrings`
- Move/Create: `Pie/Packages/PieCore/Sources/PieCore/Models/JSONValue.swift`, `JSONScanner.swift` (moved from `Pie/PiCode/Models/`, marked `public`)
- Delete: `Pie/Packages/PieCore/Sources/PieCore/RemoteJSONValue.swift` (replaced by `public typealias RemoteJSONValue = JSONValue`)
- Modify: `Pie/PiCode/Shared/Utilities/Localization.swift`, `Pie/PiCodeIOS/Shared/IOSLocalization.swift`, `Pie/Tools/SmokeTest/verify-localization.py`
- Test: `Pie/Packages/PieCore/Tests/PieCoreTests/JSONScannerTests.swift`

**Interfaces:**
- Consumes: existing `JSONValue` / `JSONScanner` explicit-stack implementation.
- Produces:
  - `PieCoreLanguage` (`system`, `english`, `simplifiedChinese`) + `PieCoreL10n.setLanguage(_:)` + `PieCoreL10n.string(_:)`
  - `public enum JSONValue: Codable, Hashable, Sendable` + `public typealias RemoteJSONValue = JSONValue` + `JSONCoding.decode(_:)` + `JSONScanner.serialize(_:)`

- [ ] **Step 1: Write failing `PieCore` unit tests in `Packages/PieCore/Tests/PieCoreTests/JSONScannerTests.swift`**

Include:
- Deeply nested JSON object (depth 200) decoded via `JSONValue.decode(from:)` (explicit stack via `JSONCoding.decode`, no stack overflow) and round-tripped via `encodedData()`.
- `PieCoreL10n.setLanguage(.simplifiedChinese)` vs `.english` resolves a sample key from `Bundle.module` `Localizable.xcstrings` dynamically at runtime.

- [ ] **Step 2: Run `swift test` in `PieCore` to confirm failure**

Run: `cd /Users/bytedance/Documents/pi-rs-community/Pie/Packages/PieCore && swift test`
Expected: FAIL (`PieCoreL10n` / `JSONCoding` not found).

- [ ] **Step 3: Enable `PieCore` resources & implement `PieCoreLocalization` + unified `JSONValue`/`JSONScanner`**

- Update `Package.swift` with `defaultLocalization: "en"` and `resources: [.process("Resources")]`.
- Create `PieCoreLocalization.swift` backed by `Synchronization.Mutex<Locale>` + `String(localized: ..., bundle: .module, locale: ...)` and seed `Resources/Localizable.xcstrings`.
- Move `JSONValue.swift` and `JSONScanner.swift` from `PiCode/Models/` into `Packages/PieCore/Sources/PieCore/Models/` as `public`, add `public typealias RemoteJSONValue = JSONValue`, keep `encodedData(prettyPrinted:)` and `decode(from:)` backed by `JSONScanner`/`JSONCoding`, delete `RemoteJSONValue.swift`, and remove `toRemoteJSONValue()` / `JSONValue(remote:)` boilerplate in `RemotePiRPCClient.swift`.
- Sync `PieCoreL10n.setLanguage(...)` from `AppLocalization` (`PiCode`) and `IOSLocalization` (`PiCodeIOS`).
- Add `--piecore` validation mode to `Tools/SmokeTest/verify-localization.py` (validating `Packages/PieCore/Sources/PieCore/Resources/Localizable.xcstrings` JSON + `zh-Hans` + format specifier parity).

- [ ] **Step 4: Run `swift test`, `xcodebuild build` (macOS + iOS), and localization checks**

Run:
```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie/Packages/PieCore && swift test && \
cd /Users/bytedance/Documents/pi-rs-community/Pie && \
xcodebuild build-for-testing -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -quiet && \
xcodebuild build-for-testing -project PiCode.xcodeproj -scheme PiCodeIOS -destination 'platform=iOS Simulator,id=976CFF1D-F8BD-48CC-BD60-848C76A9DF8F' -quiet && \
python3 Tools/SmokeTest/verify-localization.py --xcstrings Packages/PieCore/Sources/PieCore/Resources/Localizable.xcstrings --allow-no-stringsdata
```
Expected: All PASS.

- [ ] **Step 5: Commit Task 4**

```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie && git add -A && git commit -m "refactor(piecore): unify JSONValue/JSONScanner and add PieCoreLocalization bundle"
```

---

### Task 5 (Phase 1B — `PieCore`): Migrate Pure Foundation Models, Harness Contracts, `DraftStore`, `PiDiagnosticsLog`, `PiSessionJSONLDecoder` & `CanonicalPath`

**Files:**
- Move from `Pie/PiCode/Models/` → `Pie/Packages/PieCore/Sources/PieCore/Models/`:
  `RPCModels.swift`, `PiEvent.swift`, `TranscriptItem.swift`, `PermissionModels.swift`, `ExtensionUI.swift`, `ContextBudgetSnapshot.swift`, `CodemodeNestedCall.swift`, `SubagentSession.swift`, `VisualReplyModels.swift`, `PromptContext.swift`, `ReviewAnnotation.swift`, `WorktreeModels.swift`, `GitWorkspaceModels.swift`, `WorkspaceModels.swift`, `DiffReviewModels.swift`, `DiffEnhancementModels.swift`, `SessionTurnDiffModels.swift`, `Project.swift`
- Extract from `Pie/PiCode/Services/SessionIndex.swift` → `Pie/Packages/PieCore/Sources/PieCore/Models/CanonicalPath.swift`
- Move from `Pie/PiCode/Harness/` → `Pie/Packages/PieCore/Sources/PieCore/Runtime/`:
  `HarnessID.swift`, `HarnessCapabilities.swift`, `HarnessDescriptor.swift`, `HarnessInstallation.swift`, `HarnessLaunch.swift`, `AgentRuntime.swift`
- Move from `Pie/PiCode/Services/` → `Pie/Packages/PieCore/Sources/PieCore/Runtime/`:
  `DraftStore.swift`, `PiDiagnosticsLog.swift`, `PiSessionJSONLDecoder.swift`
- Modify: `PiCode` files needing `import PieCore` (where moved types are referenced); move localized strings referenced by moved files into `PieCore`'s `Localizable.xcstrings` using `PieCoreL10n`.

**Interfaces:**
- Consumes: Task 4 `JSONValue`, `JSONScanner`, `PieCoreL10n`.
- Produces: Public `PieCore` model and runtime contract layer (`RPCCommand`, `RPCResponse`, `PiEvent`, `TranscriptItem`, `GitWorkspaceState`, `GitFileChange`, `DiffSource`, `WorkspaceRootDescriptor`, `TurnCheckpointRecord`, `ReviewAnnotation`, `PromptContext`, `Attachment`, `HarnessDescriptor`, `AgentRuntime`, `DraftStore`, `PiDiagnosticsLog`, `PiSessionJSONLDecoder`, `CanonicalPath`).

- [ ] **Step 1: Audit `L10n` / `PiPaths` / `Formatters` references inside files being moved**

Check every moved file for any remaining `PiCode`-only helper call (`L10n`, `Formatters`, `abbreviatingHomeDirectory`, etc.); switch `L10n` calls in moved files to `PieCoreL10n` and copy their `zh-Hans` entries into `Packages/PieCore/Sources/PieCore/Resources/Localizable.xcstrings`; move any tiny pure-Foundation string/path extension needed (`abbreviatingHomeDirectory`, `isAbsolutePath`, compact byte/count formatter) into `PieCore`.

- [ ] **Step 2: Move files into `Packages/PieCore/Sources/PieCore/` and expose `public` APIs**

Update access control (`public` on types, initializers, properties, methods consumed by `PiCode`/`PiCodeIOS`/`Tests`) and add `import PieCore` to `PiCode` files as required by the compiler. Ensure `PiCode` has zero duplicate file copies.

- [ ] **Step 3: Run full test & localization verification across all 3 targets**

Run:
```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie/Packages/PieCore && swift test && \
cd /Users/bytedance/Documents/pi-rs-community/Pie && \
xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -quiet && \
xcodebuild test -project PiCode.xcodeproj -scheme PiCodeIOS -destination 'platform=iOS Simulator,id=976CFF1D-F8BD-48CC-BD60-848C76A9DF8F' -quiet && \
python3 Tools/SmokeTest/verify-localization.py && \
python3 Tools/SmokeTest/verify-localization.py --xcstrings Packages/PieCore/Sources/PieCore/Resources/Localizable.xcstrings --allow-no-stringsdata
```
Expected: All PASS, 0 warnings, 0 localization errors.

- [ ] **Step 4: Commit Task 5**

```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie && git add -A && git commit -m "refactor(piecore): extract pure Foundation models, harness contracts, DraftStore, and JSONL decoder"
```

---

### Task 6 (Phase 2A — `PieCore`): Remote Gateway Client Extensions, `WorkspaceBackend`, `RemoteWorkspaceBackend` & `SessionPreferencesPort`

**Files:**
- Modify: `Pie/Packages/PieCore/Sources/PieCore/RemoteProtocolModels.swift`
- Modify: `Pie/Packages/PieCore/Sources/PieCore/RemoteGatewayClient.swift`
- Modify: `Pie/Packages/PieCore/Sources/PieCore/Models/RPCModels.swift` (add optional `blobIds: [String] = []` to `.prompt`, `.steer`, `.followUp`)
- Create: `Pie/Packages/PieCore/Sources/PieCore/Backend/SessionPreferencesPort.swift`
- Create: `Pie/Packages/PieCore/Sources/PieCore/Backend/WorkspaceBackend.swift` (defines `WorkspaceCapabilities`, `RemoteSessionTarget`, `WorkspaceFileSearchMatch`, `PreparedPromptImages`, `CheckpointRestoreOutcome`, `SessionRuntimeLaunchContext`, `SessionRuntimeFactory`, `WorkspaceBackend`)
- Create: `Pie/Packages/PieCore/Sources/PieCore/Backend/RemoteWorkspaceBackend.swift`
- Test: `Pie/Packages/PieCore/Tests/PieCoreTests/RemoteWorkspaceBackendTests.swift`

**Interfaces:**
- Consumes: `RemoteConnectionSupervisor`, `RemoteGatewayClient`, `HostDescriptor`, `RemoteScope`, Task 5 models.
- Produces:
  - `RemoteSessionKind` (`"main" | "sidecar"`), `CreateRemoteSessionRequest(cwd:workspacePreset:sessionKind:parentSessionId:...)`
  - `RemoteGatewayClient.gitBranches(workspaceID:)`, `.gitBranchChanges(workspaceID:base:)`, `.promoteSession(_:)`
  - `public protocol SessionRuntimeFactory: Sendable`
  - `public protocol WorkspaceBackend: AnyObject, Sendable`
  - `public final class RemoteWorkspaceBackend: WorkspaceBackend`
  - `public protocol SessionPreferencesPort: AnyObject` (`@MainActor`)

- [ ] **Step 1: Write failing unit tests in `Packages/PieCore/Tests/PieCoreTests/RemoteWorkspaceBackendTests.swift`**

Using a `URLProtocol` stubbed `RemoteGatewayClient` / `RemoteConnectionSupervisor`:
- `testRemoteWorkspaceBackendMapsGitStatusAndBranchChanges`: asserts `fetchWorkspaceGitState` maps `RemoteGitStatusResponse` to single-root `GitWorkspaceState` keyed to `remoteTarget.cwd` (never touching local disk), `branches` returns `branches` + `defaultBaseRef`, and `branchChanges` maps `additions`/`deletions`.
- `testRemoteWorkspaceBackendAppliesHunkMappings`: asserts `(cached: true, reverse: false)` sends `action="stage"`, `(cached: true, reverse: true)` sends `action="unstage"`, `(cached: false, reverse: true)` sends `action="revert"`.
- `testRemoteWorkspaceBackendUploadsImageBlobsInsteadOfInlineBase64`: asserts `preparePromptImages` calls `POST /v1/blobs` and returns `PreparedPromptImages(inlineImages: [], blobIds: ["blob_1"])`, and `RPCCommand.prompt(message:images:blobIds:behavior:)` serializes `"blobIds"`.
- `testObserverScopesGateCapabilitiesAndBlockWrites` (pins Review Focus #5): asserts an `observer` `RemoteSessionTarget` produces `capabilities` without `.gitHunkWrite`, `.gitCommit`, `.isolatedSidecar`, `.blobAttachments`, and rejects write calls cleanly without firing HTTP mutations.
- `testRemoteIsolatedSidecarCreateAndPromotePayload`: asserts `createIsolatedSidecarSession(parentSessionID:)` sends `sessionKind: "sidecar"` + `parentSessionId` and `promoteSession(_:)` calls `POST /v1/sessions/:id/promote`.

- [ ] **Step 2: Run `swift test` to confirm failure**

Run: `cd /Users/bytedance/Documents/pi-rs-community/Pie/Packages/PieCore && swift test --filter RemoteWorkspaceBackendTests`
Expected: FAIL (types not defined).

- [ ] **Step 3: Extend `RemoteProtocolModels.swift`, `RemoteGatewayClient.swift`, and `RPCModels.swift`**

- Add `RemoteSessionKind` (`main`, `sidecar`), `RemoteGitBranchesResponse`, `RemoteGitBranchFileChange`, `RemoteGitBranchChangesResponse`, `RemotePromoteSessionResponse`, plus `sessionKind` & `parentSessionId` on `CreateRemoteSessionRequest`.
- Add `gitBranches`, `gitBranchChanges`, `promoteSession` methods on `RemoteGatewayClient`.
- Add `blobIds: [String] = []` to `RPCCommand.prompt`, `.steer`, `.followUp` (serialized only when non-empty).

- [ ] **Step 4: Implement `SessionPreferencesPort.swift`, `WorkspaceBackend.swift`, and `RemoteWorkspaceBackend.swift`**

- `RemoteWorkspaceBackend` derives `WorkspaceCapabilities` solely from remote topology + `remoteTarget.grantedScopes` (no legacy-daemon probing!):
  - Always includes `.fileTreeAndRead`, `.fileSearch` (when `.filesRead`), `.gitStatusAndDiff`, `.gitBranchReview` (when `.gitRead`), `.gitHunkWrite`, `.gitCommit` (when `.gitWrite`), `.blobAttachments`, `.isolatedSidecar`, `.backgroundTakeover` (when `.sessionWrite`).
  - Never includes `.localFilesystem`, `.turnCheckpoints`, `.gitBranchSwitchAndCommits`, `.localProjectTrust`, `.localSessionHistory`.
  - Lazily resolves `workspaceID` via `client.listProjects()` longest-prefix match against `remoteTarget.cwd` if `remoteTarget.workspaceID == nil`.

- [ ] **Step 5: Run `PieCore` tests**

Run: `cd /Users/bytedance/Documents/pi-rs-community/Pie/Packages/PieCore && swift test`
Expected: PASS.

- [ ] **Step 6: Commit Task 6**

```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie && git add -A && git commit -m "feat(piecore): add WorkspaceBackend, RemoteWorkspaceBackend, branch/sidecar client APIs, and blobIds RPC support"
```

---

### Task 7 (Phase 2B — `PiCode`): `LocalMacRuntimeFactory`, `LocalMacWorkspaceBackend` & Orthogonal Composition

**Files:**
- Create: `Pie/PiCode/Services/LocalMacRuntimeFactory.swift`
- Create: `Pie/PiCode/Services/LocalMacWorkspaceBackend.swift`
- Modify: `Pie/PiCode/Services/PreferencesStore.swift` (conform to `SessionPreferencesPort`)
- Modify: `Pie/PiCode/App/AppState.swift` (wire orthogonal `(runtimeFactory, workspaceBackend)` selection for pure local, local-managed-daemon sync, and external remote sessions)
- Test: `Pie/PiCodeTests/RemoteModeTests.swift`

**Interfaces:**
- Consumes: Task 6 `SessionRuntimeFactory`, `WorkspaceBackend`, `RemoteWorkspaceBackend`, `SessionPreferencesPort`, `RemoteSessionTarget`.
- Produces:
  - `LocalMacRuntimeFactory: SessionRuntimeFactory` (in `PiCode/Services/`, launches local `PiRPCClient` + optional ephemeral `BrowserMCPBridge` `--mcp-server`)
  - `RemoteRuntimeFactory: SessionRuntimeFactory` (created in `PiCode/Services/` alongside `RemotePiRPCClient.swift`, then moved into `PieCore/Runtime/` with `RemotePiRPCClient.swift` in Task 8)
  - `LocalMacWorkspaceBackend: WorkspaceBackend` (wraps `GitStatusService`, `GitWriteService`, `GitRepositoryDiscoveryService`, `GitCheckpointService`, `CheckpointCatalogStore`, `ProjectTrustService`, `ProjectFileIndex`, `SharedDocumentStore`)

- [ ] **Step 1: Write failing tests in `Pie/PiCodeTests/RemoteModeTests.swift`**

Add test pinning Review Focus #3:
- `testLocalManagedDaemonSessionComposesRemoteRuntimeWithLocalWorkspaceBackend`: builds a `HostDescriptor` representing `This Mac (Managed Daemon)` and asserts that `AppState`'s backend resolver returns `LocalMacWorkspaceBackend` (`.localFilesystem`, `.turnCheckpoints`, `.gitBranchSwitchAndCommits` all present) alongside `RemoteRuntimeFactory` (`isLocalManagedDaemon == true`), while an external `HostDescriptor` returns `RemoteWorkspaceBackend` (`!capabilities.contains(.localFilesystem)`).

- [ ] **Step 2: Implement `LocalMacRuntimeFactory`, `LocalMacWorkspaceBackend`, and `PreferencesStore: SessionPreferencesPort`**

- Wrap existing `GitStatusService`, `GitWriteService`, `GitRepositoryDiscoveryService`, `GitCheckpointService`, `CheckpointCatalogStore`, `ProjectTrustService`, `ProjectFileIndex`, `SharedDocumentStore` inside `LocalMacWorkspaceBackend` with zero behavior change to local macOS flows.
- Add `RemoteRuntimeFactory` in `PiCode/Services/` (moved to `PieCore` with `RemotePiRPCClient` in Task 8) and conform `PreferencesStore` to `SessionPreferencesPort`.
- Add helper `AppState.resolveSessionBackends(for host: HostDescriptor?, cwd: String, sessionID: String?, initialProfile:)` implementing the 3-topology matrix from Spec §5.1.

- [ ] **Step 3: Run macOS unit tests**

Run: `cd /Users/bytedance/Documents/pi-rs-community/Pie && xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -quiet`
Expected: PASS.

- [ ] **Step 4: Commit Task 7**

```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie && git add -A && git commit -m "feat(pie): add LocalMacRuntimeFactory, LocalMacWorkspaceBackend, and orthogonal managed-daemon composition"
```

---

### Task 8 (Phase 3A — `PieCore`): Migrate `PiSessionController`, Transcript Engine & Dual-Profile `RemotePiRPCClient` into `PieCore`

**Files:**
- Move from `Pie/PiCode/Services/` → `Pie/Packages/PieCore/Sources/PieCore/Runtime/`: `RemotePiRPCClient.swift`, `RemoteRuntimeFactory.swift`
- Move from `Pie/PiCode/Features/Session/` & `Pie/PiCode/Features/Conversation/` → `Pie/Packages/PieCore/Sources/PieCore/Session/`:
  `TranscriptBuilder.swift`, `TranscriptHistoryUtils.swift`, `ConversationTurnModel.swift`, `ProcessFocusNarrator.swift`, `SessionWriteDiffBuilder.swift`, `PiSessionController.swift`
- Modify: `Pie/PiCode/App/AppState.swift`, `Pie/PiCode/App/SidecarCoordinator.swift`, `Pie/PiCode/App/SubagentCoordinator.swift` (pass `runtimeFactory` + `workspaceBackend` + `preferences` into `PieCore.PiSessionController`)
- Test: `Pie/Packages/PieCore/Tests/PieCoreTests/UnifiedSessionControllerTests.swift`

**Interfaces:**
- Consumes: Tasks 4–7 (`WorkspaceBackend`, `SessionRuntimeFactory`, `SessionPreferencesPort`, `PieCoreL10n`, `DraftStore`).
- Produces:
  - `public final class PiSessionController` in `PieCore` with:
    - `public let workspaceBackend: any WorkspaceBackend`
    - `public var workspaceCapabilities: WorkspaceCapabilities`
    - `public var isExternalRemoteWorkspace: Bool { !workspaceCapabilities.contains(.localFilesystem) }`
    - `public private(set) var sessionProfile: RemoteSessionProfile`
    - `public private(set) var pendingDaemonApprovals: [RemotePendingApproval]`
    - `public var canWriteSession / canDecideApprovals / canChangePermissionMode / canReadGit / canWriteGit / canReadFiles: Bool`
    - `public func resolveDaemonApproval(id:action:note:) async`
    - `public func takeoverBackgroundSession() async -> Bool`
    - `public func listFileTree(relativePath:depth:includeHidden:) async throws -> RemoteFileTreeResponse`
    - `public func readFileContent(relativePath:startLine:endLine:) async throws -> RemoteFileContentResponse`
    - `public func searchWorkspaceFiles(query:limit:) async -> [WorkspaceFileSearchMatch]`
    - `public func commitChanges(message:stageAll:repositoryRoot:) async throws -> String?`

- [ ] **Step 1: Write failing unit tests in `Packages/PieCore/Tests/PieCoreTests/UnifiedSessionControllerTests.swift`**

Pin Review Focus #4 & core unified engine behavior:
- `testBackgroundProfileSuppressesRPCRefreshHydratesSnapshotStreamsDaemonEventsAndTakeover`:
  1. Start `PiSessionController` with a stubbed `AgentRuntime` + `.background` `RemoteSessionTarget`.
  2. Assert **zero** `get_state` / `get_messages` RPC commands are sent before takeover.
  3. Deliver a `DaemonSessionSnapshot` with 2 messages + 1 `pendingApproval`; assert `transcript` contains both messages and `pendingDaemonApprovals.count == 1`.
  4. Deliver `DaemonEvent` frames (`TextDelta`, `ToolStart`, `ToolEnd`, `ApprovalResolved`); assert live streaming updates `transcript` and clears the resolved approval.
  5. Call `takeoverBackgroundSession()`; assert `sessionProfile == .interactive` and `refreshAll()` RPCs now execute.
- `testRemoteImageAttachmentsUseBlobIdsOnPrompt`:
  1. Configure `PiSessionController` with a mock `WorkspaceBackend` returning `blobIds: ["blob_42"]`.
  2. Call `send(text: "check this", attachments: [pngAttachment])`.
  3. Assert outbound `RPCCommand.prompt` carries `blobIds: ["blob_42"]` and `images: []`.
- `testObserverRemoteSessionBlocksSendAndMutations`:
  1. Configure `PiSessionController` with `observer` `RemoteSessionTarget`.
  2. Assert `canWriteSession == false`, `canWriteGit == false`, and `send(...)` returns `false` without dispatching an RPC command.

- [ ] **Step 2: Move `RemotePiRPCClient` and Transcript engine files into `PieCore`**

- Upgrade `RemotePiRPCClient` callbacks to forward `onSnapshotSynced(profile, epoch, seq, snapshot)` and `onDaemonEvent(event)` from `RemoteSessionSubscriber`.
- Move `TranscriptBuilder`, `TranscriptHistoryUtils`, `ConversationTurnModel`, `ProcessFocusNarrator`, `SessionWriteDiffBuilder` into `PieCore` with `public` APIs and `PieCoreL10n` strings (migrating their `zh-Hans` entries into `PieCore/Resources/Localizable.xcstrings`).

- [ ] **Step 3: Move `PiSessionController.swift` into `PieCore` and route all host I/O through `workspaceBackend` + `runtimeFactory`**

- Replace direct `GitStatusService` / `GitCheckpointService` / `ProjectTrustService` / `SharedDocumentStore` / `PreferencesStore` / `PiRPCClient` instantiations with injected `runtimeFactory: any SessionRuntimeFactory`, `workspaceBackend: any WorkspaceBackend`, and `preferences: any SessionPreferencesPort`.
- Implement `.background` dual-profile snapshot hydration, `DaemonEvent` reduction, `pendingDaemonApprovals`, `resolveDaemonApproval`, and `takeoverBackgroundSession()`.
- Route `send(...)` image preparation through `workspaceBackend.preparePromptImages(...)` so remote prompts transmit `blobIds`.
- Move `PiSessionController`'s 120 `L10n` strings to `PieCoreL10n` + `PieCore/Resources/Localizable.xcstrings`.

- [ ] **Step 4: Update `PiCode` call sites and run full tests + localization verification**

Run:
```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie/Packages/PieCore && swift test && \
cd /Users/bytedance/Documents/pi-rs-community/Pie && \
xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -quiet && \
python3 Tools/SmokeTest/verify-localization.py && \
python3 Tools/SmokeTest/verify-localization.py --xcstrings Packages/PieCore/Sources/PieCore/Resources/Localizable.xcstrings --allow-no-stringsdata
```
Expected: All PASS, 0 warnings, 0 localization errors.

- [ ] **Step 5: Commit Task 8**

```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie && git add -A && git commit -m "refactor(piecore): migrate PiSessionController and transcript engine into PieCore with dual-profile support"
```

---

### Task 9 (Phase 3B — `PiCode`): macOS Remote Workbench UI (Review, Files, Read-Only Preview & Composer)

**Files:**
- Create: `Pie/PiCode/Features/Inspector/RemoteFilesTreeView.swift`
- Create: `Pie/PiCode/Features/Inspector/RemoteFilePreviewTab.swift`
- Modify: `Pie/PiCode/Features/Inspector/InspectorView.swift`
- Modify: `Pie/PiCode/Features/Inspector/DiffReviewView.swift`
- Modify: `Pie/PiCode/Features/Inspector/TurnDiffReviewView.swift`
- Modify: `Pie/PiCode/Features/Inspector/ReviewScopePickers.swift`
- Modify: `Pie/PiCode/Features/Palette/GitCommitPRSheets.swift`
- Modify: `Pie/PiCode/Features/Composer/ComposerView.swift`
- Modify: `Pie/PiCode/Features/Session/SessionView.swift`
- Modify: `Pie/PiCode/Localizable.xcstrings`

**Interfaces:**
- Consumes: Task 8 `PiSessionController` (`workspaceCapabilities`, `canWriteSession`, `canWriteGit`, `isBackgroundDaemonSession`, `pendingDaemonApprovals`, `listFileTree`, `readFileContent`, `searchWorkspaceFiles`, `commitChanges`, `resolveDaemonApproval`, `takeoverBackgroundSession`).
- Produces: Native macOS remote `Review` (Session / Uncommitted / Branch + Hunk + Commit), `Files` (lazy remote tree + syntax-highlighted read-only preview with annotations), and `Composer` (`@file` remote search, `/v1/blobs` images, observer banner, background Takeover & inline daemon approvals tray).

- [ ] **Step 1: Wire `Review` (`TurnDiffReviewView`, `DiffReviewView`, `ReviewScopePickers`, `GitCommitPushPRSheet`) to `workspaceCapabilities`**

- Filter `ReviewScopePickers` options by `controller.workspaceCapabilities`: hide `Commits` when `!.gitBranchSwitchAndCommits`, keep `Session` + `Uncommitted` + `Branch` (powered by `controller.branches()`, `resolveDefaultBaseRef()`, `branchChanges()`, `branchDiff()`), hide `Turn Checkpoints` restore when `!.turnCheckpoints`.
- Gate Hunk `Stage / Unstage / Revert` buttons by `controller.canWriteGit && controller.workspaceCapabilities.contains(.gitHunkWrite)`.
- In `GitCommitPushPRSheet`: when `controller.isExternalRemoteWorkspace`, call `controller.commitChanges(message:stageAll:)`, hide local `Push` / `gh PR` controls, and display target host badge (`Commit on <HostName>`).
- Never call `FileManager.default`, `SharedDocumentStore`, `WorkspaceLauncher.reveal`, or `openInVSCode` when `!controller.workspaceCapabilities.contains(.localFilesystem)`.

- [ ] **Step 2: Build `RemoteFilesTreeView` and `RemoteFilePreviewTab` and wire into `InspectorView`**

- When `!controller.workspaceCapabilities.contains(.localFilesystem)`:
  - `Files` tab renders `RemoteFilesTreeView`: root toolbar (filter, hidden-files toggle, collapse, refresh), lazy directory expansion calling `controller.listFileTree(relativePath:depth:includeHidden:)`, overlaid with remote Git status badges.
  - Opening any file (from `RemoteFilesTreeView` or transcript `path:line` link) opens `RemoteFilePreviewTab`: calls `controller.readFileContent(relativePath:startLine:endLine:)`, renders numbered syntax-highlighted code with truncation banner, `Read-only · <HostName>` pill, scroll-to-line, and Stage 4 universal annotations (`Annotate Selection`, `Quote in Main Chat`, and `Ask Sidecar` when `controller.canWriteSession`).

- [ ] **Step 3: Wire `ComposerView` and `SessionView` for remote search, observer mode, and background takeover/approvals**

- Update `ComposerView` `@file` search to call `controller.searchWorkspaceFiles(query:limit:)` (with 120ms debounce when `controller.isExternalRemoteWorkspace`).
- When `!controller.canWriteSession`: show observer read-only bar and disable send/pause/stop/attachment controls.
- When `controller.isBackgroundDaemonSession`: show detached tray banner above Composer listing any inline `controller.pendingDaemonApprovals` (`Approve` / `Approve Session` / `Reject` with optional note) plus one-click `Take Over` button calling `controller.takeoverBackgroundSession()`.

- [ ] **Step 4: Add `en` + `zh-Hans` strings, build, and run tests + localization verification**

Run:
```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie && \
xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -quiet && \
python3 Tools/SmokeTest/verify-localization.py
```
Expected: PASS, 0 localization errors.

- [ ] **Step 5: Commit Task 9**

```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie && git add -A && git commit -m "feat(pie): wire macOS remote Review, Files preview, Composer @file/blobs, and background takeover UI"
```

---

### Task 10 (Phase 3C — `PiCode`): Remote Isolated Sidecar, Unified Remote Approvals Inbox & macOS Regression Tests

**Files:**
- Create: `Pie/PiCode/Features/Sidebar/RemoteApprovalsPopoverView.swift`
- Modify: `Pie/PiCode/Services/SidecarSessionStore.swift` (persist optional `remoteHostID` + `remoteSidecarSessionID` on `SidecarBinding`)
- Modify: `Pie/PiCode/App/SidecarCoordinator.swift` (launch isolated remote Sidecar via `sessionKind: "sidecar"` for external remote sessions, support `Promote to Main Session` via `promoteSession`, cleanup via `deleteSession`, hide for `observer`)
- Modify: `Pie/PiCode/Features/Sidebar/SidebarRemoteHostsGroup.swift`, `Pie/PiCode/Features/Sidebar/MobilePairingPopoverView.swift`, `Pie/PiCode/Features/Settings/RemoteHostsSettingsView.swift`, `Pie/PiCode/App/AppState.swift`
- Modify: `Pie/PiCode/Localizable.xcstrings`
- Test: `Pie/PiCodeTests/RemoteModeTests.swift`

**Interfaces:**
- Consumes: Task 8 `PiSessionController`, Task 6 `RemoteWorkspaceBackend` (`createIsolatedSidecarSession`, `promoteSession`, `deleteSession`), `RemoteHostsCatalog`, `RemoteConnectionSupervisor.resolveDaemonApproval`.
- Produces:
  - `RemoteApprovalsPopoverView` clickable from every remote approval badge (Sidebar, MobilePairingPopover, RemoteHostsSettings)
  - Remote isolated Sidecar full lifecycle (create / reopen / float / dock / pop-out / promote / delete)
  - Remote session context menu actions (`Take Over`, `Delete Session…`)

- [ ] **Step 1: Implement `RemoteApprovalsPopoverView` and wire Sidebar / Popover / Settings approval badges & context menus**

- Clicking any remote approval count badge opens `RemoteApprovalsPopoverView` listing `RemoteUnifiedApprovalItem` entries:
  - Interactive permission items: click jumps straight to `state.openRemoteSession(...)`.
  - Background daemon approval items: inline `Approve`, `Approve Session`, and `Reject` (with optional note field) calling `supervisor.resolveDaemonApproval(...)`, followed by `state.remoteCatalog.refresh(host:remoteHosts:)`.
- Add context menu actions to `SidebarRemoteSessionRow`:
  - `Take Over as Interactive` (shown when `session.profile == .background && host.hasScope(.sessionWrite)`) → calls `takeoverSession` then opens session.
  - `Delete Session…` (with confirmation alert respecting `preferences.confirmBeforeDeletingSessions`) → calls `client.deleteSession(session.sessionId)`, tears down any open controller/sidecar, and refreshes `remoteCatalog`.

- [ ] **Step 2: Implement remote isolated Sidecar in `SidecarSessionStore` & `SidecarCoordinator`**

- Extend `SidecarBinding` with optional `remoteHostID: String?` and `remoteSidecarSessionID: String?` (backwards-compatible Codable).
- In `SidecarCoordinator.makeController`:
  - If `mainController.workspaceCapabilities.contains(.localFilesystem)` (pure local OR local-managed-daemon sync): keep existing local Sidecar path unchanged.
  - Else (external remote workspace):
    - Require `mainController.canWriteSession`.
    - Reuse persisted `remoteSidecarSessionID` or call `mainController.workspaceBackend.createIsolatedSidecarSession(parentSessionID: mainController.sessionId)` (`sessionKind: "sidecar"`).
    - Construct `PiSessionController` with `RemoteRuntimeFactory` + `RemoteWorkspaceBackend` + `isSidecar: true` — **zero local process, zero `SharedDocumentStore`, zero local disk touch**.
    - Wire `promoteToMainSession` to call `promoteSession(sidecarSessionID)` and refresh `remoteCatalog`; wire teardown/clear to call `deleteSession(sidecarSessionID)`.

- [ ] **Step 3: Add macOS regression tests in `Pie/PiCodeTests/RemoteModeTests.swift`**

Pin Review Focus #3 and #5:
- `testExternalRemoteSessionNeverTouchesMatchingLocalDirectory`: creates a real temporary local directory with a file + git repo, opens a `PiSessionController` backed by a stub `RemoteWorkspaceBackend` whose `cwd` equals that exact local path, invokes `refreshGit`, `searchWorkspaceFiles`, `listFileTree`, `readFileContent`, and asserts all calls hit the stub backend and never read the local disk directory.
- `testRemoteSidecarCreationUsesSidecarSessionKindAndSkipsLocalProcess`: verifies `SidecarCoordinator` launches external remote Sidecar via `sessionKind: "sidecar"` without requiring local `pi` installation, and blocks launch when `observer`.
- `testLocalManagedDaemonSidecarStaysLocal`: verifies `isLocalManagedHost` retains local workspace capabilities and local Sidecar behavior.

- [ ] **Step 4: Add `en` + `zh-Hans` strings, run macOS tests & localization verification**

Run:
```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie && \
xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -quiet && \
python3 Tools/SmokeTest/verify-localization.py
```
Expected: PASS, 0 localization errors.

- [ ] **Step 5: Commit Task 10**

```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie && git add -A && git commit -m "feat(pie): add isolated remote Sidecar, unified RemoteApprovalsPopoverView, and remote session management"
```

---

### Task 11 (Phase 4 — `PiCodeIOS` + `PieCore`): Converge iOS onto Unified `PiSessionController` & Retire Duplicate Remote Engines

**Files:**
- Create: `Pie/PiCodeIOS/Shared/IOSSessionPreferences.swift`
- Modify: `Pie/PiCodeIOS/App/IOSAppModel.swift`
- Modify: `Pie/PiCodeIOS/Features/Conversation/IOSConversationView.swift`
- Modify: `Pie/PiCodeIOS/Features/Conversation/IOSComposerView.swift`
- Modify: `Pie/PiCodeIOS/Features/Inspector/IOSWorkspaceInspectorSheet.swift`
- Modify: `Pie/PiCodeIOS/Features/Sessions/IOSSessionsView.swift`
- Modify: `Pie/PiCodeIOS/Features/Approvals/IOSApprovalsView.swift`
- Modify: `Pie/PiCodeIOS/Localizable.xcstrings`
- Delete: `Pie/Packages/PieCore/Sources/PieCore/RemoteSessionStore.swift`, `RemoteTranscriptReducer.swift`, `RemoteTranscriptTurns.swift`
- Modify: `Pie/Packages/PieCore/Tests/PieCoreTests/PieCoreTests.swift` (drop tests targeting retired duplicate reducers; keep all protocol/host/route/pairing/supervisor tests alongside `UnifiedSessionControllerTests`)
- Test: `Pie/PiCodeIOSTests/PiCodeIOSTests.swift`

**Interfaces:**
- Consumes: Task 8 `PieCore.PiSessionController`, `ConversationTurnModel`, `ProcessFocusNarrator`, `RemoteWorkspaceBackend`, `DraftStore`, `SessionPreferencesPort`.
- Produces: Single unified `PiSessionController` engine across macOS and iOS with zero duplicate transcript reducers in `PieCore`.

- [ ] **Step 1: Add `IOSSessionPreferences` and migrate `IOSAppModel` from `RemoteSessionStore` to `PieCore.PiSessionController`**

- Implement `IOSSessionPreferences: SessionPreferencesPort` backed by `UserDefaults`.
- Store `sessionControllers: [String: PiSessionController]` and shared `drafts: DraftStore` in `IOSAppModel`, constructing each controller with `RemoteRuntimeFactory` + `RemoteWorkspaceBackend` + `IOSSessionPreferences`.

- [ ] **Step 2: Migrate `IOSConversationView`, `IOSComposerView`, `IOSWorkspaceInspectorSheet`, and `IOSSessionsView`**

- `IOSConversationView` renders `ConversationTurnModel.build(...)` + `ProcessFocusNarrator` directly from `controller.transcript` while keeping native `IOSMarkdownView` cards and existing visual layout.
- `IOSComposerView` binds to `controller` (`canWriteSession`, `availableModels`, `availableThinkingLevels`, `permissionMode`, `pendingPermissionRequests`, `pendingDaemonApprovals`, `dialogs`, `isSuspended`, `canContinueStopped`, `pendingRecovery`, `drafts`, image attachments via `controller.send(...)` → `/v1/blobs`, and `takeoverBackgroundSession()`).
- `IOSWorkspaceInspectorSheet` calls `controller.refreshGit()`, `controller.diff(...)`, `controller.branches()`, `controller.branchChanges(...)`, `controller.commitChanges(...)`, `controller.listFileTree(...)`, `controller.readFileContent(...)`, `controller.searchWorkspaceFiles(...)` — gaining remote `Branch` review parity on iOS automatically!

- [ ] **Step 3: Delete retired duplicate files in `PieCore` and update tests**

Delete `RemoteSessionStore.swift`, `RemoteTranscriptReducer.swift`, `RemoteTranscriptTurns.swift`; clean up obsolete assertions in `PieCoreTests.swift` (ensuring equivalent coverage exists in `UnifiedSessionControllerTests.swift`); expand `PiCodeIOSTests.swift` to verify `IOSAppModel` controller caching, `.background` takeover, and unified `ConversationTurnModel` rendering on iOS.

- [ ] **Step 4: Run complete 3-target verification suite & 3-catalog localization validation**

Run:
```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie/Packages/PieCore && swift test && \
cd /Users/bytedance/Documents/pi-rs-community/Pie && \
xcodebuild test -project PiCode.xcodeproj -scheme PiCode -destination 'platform=macOS' -quiet && \
xcodebuild test -project PiCode.xcodeproj -scheme PiCodeIOS -destination 'platform=iOS Simulator,id=976CFF1D-F8BD-48CC-BD60-848C76A9DF8F' -quiet && \
python3 Tools/SmokeTest/verify-localization.py && \
IOS_SD=$(ls -td ~/Library/Developer/Xcode/DerivedData/PiCode-*/Build/Intermediates.noindex/PiCode.build/Debug-iphonesimulator/PiCodeIOS.build/Objects-normal/* | head -n 1) && \
python3 Tools/SmokeTest/verify-localization.py --xcstrings PiCodeIOS/Localizable.xcstrings --stringsdata-dir "$IOS_SD" && \
python3 Tools/SmokeTest/verify-localization.py --xcstrings Packages/PieCore/Sources/PieCore/Resources/Localizable.xcstrings --allow-no-stringsdata
```
Expected: All 3 test suites PASS, 0 Swift 6 warnings, all 3 localization catalogs report 0 errors.

- [ ] **Step 5: Commit Task 11**

```bash
cd /Users/bytedance/Documents/pi-rs-community/Pie && git add -A && git commit -m "refactor(ios,piecore): converge PiCodeIOS onto unified PiSessionController and retire duplicate remote engines"
```
