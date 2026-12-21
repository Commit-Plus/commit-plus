# Questions & Implementation Notes

No open spec/design questions blocked implementation.

## Implementation notes

### What was built

1. **Shared Git & checkpoint closure in the `commit` CLI (`scripts/build-command-line.sh`, `command-line/inputs.xcfilelist`)**
   - Split app-only seams without changing app behavior: moved `GitPatchApplying` into `macgit/Services/GitPatchApplying.swift`, `WorkingTreeCheckpointRetentionPolicy.forPlan` into `macgit/Models/WorkingTreeCheckpointRetentionPolicy+Plan.swift`, read-only status/state helpers (`statusReadEnvironment`, `status(for:)`, `inProgressOperation`, `isRebaseInProgress`, `tipHash`) into `macgit/Services/GitStatusService+StatusRead.swift`, and removed the `AdvancedSettingsStore` / `FirebaseBootstrap` direct references from `GitCommandLogStore` and `RepositoryActionAuditStore`.
   - Added `RepositoryActionAudit.isDisabledForProcess` and set it in `CommitCommand` and `command-line/Tests.swift` so the CLI never opens the SQLite audit database.
   - Rewrote `RepositoryActionAudit.redactedOutput` to a linear non-regex scanner (capped 32-char backward scheme walk advancing to the first ASCII letter, forward userinfo scan to `@`) so large diffs cannot trigger quadratic regex backtracking.

2. **Checkpoint model & timeline (`WorkingTreeCheckpoint.swift`, `GitStatusService+Checkpoint.swift`, `WorkingTreeCheckpointsView.swift`)**
   - Added `WorkingTreeCheckpointTrigger.agent` (display name `"Agent"`, SF Symbol `"sparkles"`, `isAutoPrunable = true`) and optional `sessionLabel` persisted in the `Checkpoint-Session` trailer.
   - Updated `WorkingTreeCheckpointsView` to display the session label and purple agent trigger tint in both the timeline rows and detail header.

3. **MCP server in the `commit` CLI (`command-line/CommitCommand.swift`, `command-line/MCPServer.swift`, `command-line/MCPTools.swift`, `command-line/AgentSocketClient.swift`, `macgit/Models/AgentProtocolModels.swift`)**
   - Routed `commit mcp [<folder>]`, `commit [<folder>]`, and `--help` (listing `mcp`).
   - Implemented newline-delimited JSON-RPC 2.0 over injectable I/O (`initialize` version negotiation for `2025-06-18` / `2025-03-26`, `notifications/initialized`, `ping`, `tools/list`, `tools/call`, error responses, stderr-only logging).
   - Mapped `clientInfo.name` to readable session identities (`Claude Code`, `Codex`, or sanitized <= 40-char client name) with `"<name> session HH:mm"` labels.
   - Bound all tools to the canonical worktree root with `WorktreePathValidator` rejecting absolute paths, `..` traversal, and symlink escapes before running Git.
   - Implemented CLI-side read-only tools (`status` 500-entry cap, `diff` 200 KB cap truncated before redaction with `--no-ext-diff --no-textconv`, `log` default 50 / max 200) and checkpoint tools (`create_checkpoint`, `list_checkpoints` max 100), plus background session-start checkpoint capture after `notifications/initialized` gated by `commitplus.checkpoints.automatic` / app `UserDefaults`.
   - Implemented credential redaction across tool results and error messages.

4. **App channel & background open (`macgit/App/AgentRequestServer.swift`, `macgit/App/MacgitApplicationDelegate.swift`, `macgit/Services/RepositoryOpenRequest.swift`, `macgit/App/RepositoryWindowRequest.swift`, `macgit/App/RepositoryWindowContext.swift`, `macgit/App/RepositoryWindowReader.swift`, `macgit/Views/MainWindow/ContentView.swift`)**
   - Implemented Unix domain socket server at `~/Library/Application Support/<bundle id>/Agent/agent.sock` (directory `0700`, socket `0600`, stale socket unlink, `getpeereid` same-UID verification, 1 MB message cap, one request/response per connection), started/stopped from `MacgitApplicationDelegate` (skipped under unit tests).
   - Added `background=1` support to `macgit://open-repository` so background opens do not activate Commit+ and order the window back when inactive.
   - CLI client connects directly, launches the bundled app in the background on `ENOENT`/`ECONNREFUSED`, retries up to 20 s, and sends best-effort non-launching `checkpoints_changed` notifications.

5. **Window mutations & attribution (`macgit/App/AgentRequestCoordinator.swift`, `macgit/App/ProtectedBranchCommitController.swift`, `macgit/Views/MainWindow/MainWindowView+AgentRequests.swift`, `macgit/Views/MainWindow/MainWindowView+InProgressOperation.swift`, `macgit/Services/RepositoryActionAuditStore.swift`, `macgit/Views/MainWindow/RepositoryActionAuditView.swift`, `macgit/Services/GitUndoModels.swift`, `macgit/App/RepositoryWindowCommandState.swift`, `macgit/App/macgitApp.swift`)**
   - Registered per-window handlers via `MainWindowView+AgentRequests.swift`, waiting up to 10 s after background open if no window is registered.
   - Enforced local `agentChangesAllowed` (default `true`, `UserDefaults` only) on every mutating tool.
   - Implemented `commit` (author/detached/unborn/in-progress/bisect/conflict validation via `RepositoryAIMutationPolicy`, non-interactive protected-branch check, staged or all, undo entry, `SyncState` refresh), `restore_checkpoint` (via `RepositoryCheckpointController` without dialog, Before Restore, undo, refresh, and `AgentRestoreBanner` with Undo button), `undo_last` (session-scoped top-of-stack ownership check + `GitUndoExecutor` preconditions), and `checkpoints_changed` reload.
   - Added `RepositoryActionAuditOrigin.agent`, nullable `actor_name` column, `RepositoryActionAudit.$agentActor` task-local, Agent pill in `RepositoryActionAuditView`, `GitUndoEntry.actor`, and agent-prefixed Undo/Redo menu and tooltip labels.

6. **Settings & docs (`macgit/Views/Common/AgentSettingsView.swift`, `AppSettingsSection.swift`, `AppSettingsDetailView.swift`, `../docs-page/features/agents-mcp.mdx`, `../docs-page/features/checkpoints.mdx`, `../docs-page/docs.json`, `../docs-page/mint.json`)**
   - Added **Settings → Agents** (not plan-gated) with the local `agentChangesAllowed` toggle, CLI install hint linking to Settings → General when uninstalled, and copyable Claude Code command & Codex `config.toml` snippet using the expanded install path.
   - Added the "Agents (MCP)" guide in `../docs-page` and linked it from the checkpoints guide.

### Test results

- `bash scripts/test-command-line.sh`: **130 passed, 0 failed** (note: updated the pre-existing `CommandLineReminderPolicy` test assertion in `command-line/Tests.swift` to pass a post-7-day cooldown timestamp matching commit `58facad0`).
- `xcodebuild -project macgit.xcodeproj -scheme macgit -destination 'platform=macOS' -only-testing:macgitTests/AgentRequestCoordinatorIntegrationTests -only-testing:macgitTests/GitCheckpointIntegrationTests -only-testing:macgitTests/RepositoryCheckpointControllerTests -only-testing:macgitTests/RepositoryActionAuditStoreTests test`: **48 passed, 0 failed**:
  - `AgentRequestCoordinatorIntegrationTests`: **9 passed, 0 failed**
  - `GitCheckpointIntegrationTests`: **17 passed, 0 failed**
  - `RepositoryCheckpointControllerTests`: **11 passed, 0 failed**
  - `RepositoryActionAuditStoreTests`: **11 passed, 0 failed**
- `mint validate` and `mint broken-links` in `../docs-page`: **passed** (0 errors, 0 broken links).
- `openspec validate add-agent-mcp-server --strict`: **valid**.
- `git diff --check` in both `macgit` and `../docs-page`: **clean** (0 issues).

### Not done / left for reviewer

- **Task 8.3** (manual end-to-end check with Claude Code and Codex against a running Commit+ instance) and **Task 8.4** (manual UI review of Settings → Agents, agent restore banner, and agent checkpoint rows) are intentionally left unticked per instructions, and the user's running Commit+ app was not launched, quit, or modified.
- All changes in both `macgit` (branch `main`) and `../docs-page` are left uncommitted for review.

## Review fixes

1. **Cold-launch duplicate window dedupe (`RepositoryWindowContext`, `AgentRequestCoordinator`, `MacgitApplicationDelegate`)**
   - Added canonicalized `RepositoryWindowContext.claimOpeningIfNeeded(for:)` and `releaseOpeningReservation(for:)` reusing `hasOpenRepository(at:)` and `reserveOpening(_:)`.
   - Wired `AgentRequestCoordinator.shared`'s background repository opener in `MacgitApplicationDelegate.applicationDidFinishLaunching` (before starting the socket server) via `openRepositoryWindow` / `pendingRepositoryRequests`.
   - Updated `AgentRequestCoordinator` to check `pendingOpens` and `claimOpening` before invoking the opener, wait for registration even when another path (such as `handleExternalURL`) already reserved the opening, and release the reservation on registration or timeout.
   - Added `testTwoRequestsDuringPendingOpenCallOpenerOnce` and `testColdLaunchAlreadyReservedOpeningSkipsOpenerAndWaitsForRegistration`.

2. **Socket ownership across concurrent instances (`AgentRequestServer`)**
   - `start()` now probes the existing socket path with `connect()` first: if a live listener responds, it logs and returns without unlinking or binding (`isListening == false`); it unlinks only when `connect()` fails with `ECONNREFUSED`.
   - Recorded the bound socket's `(st_dev, st_ino)` via `lstat` after `bind()`, and `stop()` unlinks the path only when `lstat` still matches that exact identity.
   - Added `testAgentRequestServerLiveInstanceProtectionStaleCleanupAndInodeSafeStop`.

3. **Per-repository FIFO serialization of agent mutations (`AgentRequestCoordinator`)**
   - Added a per-repository `@MainActor` FIFO turn queue (`acquireMutationTurn` / `releaseMutationTurn`) for mutating requests (`commit`, `restore_checkpoint`, `undo_last`) while keeping `checkpoints_changed` unserialized.
   - Added `testConcurrentMutationsForSameRepositoryAreSerializedInArrivalOrder`.

### Review fix test results

- `xcodebuild -project macgit.xcodeproj -scheme macgit -destination 'platform=macOS' -only-testing:macgitTests/AgentRequestCoordinatorIntegrationTests test`: **13 passed, 0 failed** (including all 4 new review-fix tests).
- `git diff --check`: **clean**.

## MCP settings

### What changed

1. **Lazy repository binding & `roots/list` (`command-line/CommitCommand.swift`, `command-line/MCPServer.swift`, `command-line/MCPTools.swift`)**
   - `commit mcp [<folder>]` no longer exits when started outside a Git repository; it completes the MCP handshake and resolves repository binding lazily after `notifications/initialized` in the order: explicit folder argument → client `roots/list` (first `file://` root inside a Git repository, 5 s timeout) → working directory.
   - Added outgoing server-to-client request/response matching in `MCPServer` so `roots/list` can be issued while continuing to read stdin.
   - When no repository is found, tool calls fail with a clear message asking the user to open a Git repository, no session checkpoint is captured, and the next tool call retries binding.

2. **`mcpServerEnabled` local switch (`macgit/Models/AgentProtocolModels.swift`, `command-line/MCPTools.swift`, `macgit/App/AgentRequestCoordinator.swift`)**
   - Added local-only `UserDefaults` key `mcpServerEnabled` (default `true`), checked on every tool call and before session-start checkpoint capture in the CLI, and on every mutating request in the app coordinator.

3. **Settings → MCP & Connect a Client sheet (`macgit/Views/Common/MCPSettingsView.swift`, `macgit/Views/Common/ConnectMCPClientSheet.swift`, `AppSettingsSection.swift`, `AppSettingsDetailView.swift`)**
   - Replaced `AgentSettingsView` / `.agents` with `MCPSettingsView` / `.mcp` ("MCP") using native grouped-form sections: first group has the **MCP server** toggle and **Clients → Connect a Client…** button; second group (**Access**) has **Allow clients to change repositories** and an Audit-tab footer.
   - Built `ConnectMCPClientSheet` showing "On This Mac" with client icons (reusing existing `claude-icon`, `chatgpt`, `github-copilot`, `gemini` assets and SF Symbols for Cursor, VS Code, Antigravity), per-client configuration descriptions, Install / Update / Installed + Remove / Not found states, inline progress & errors, and a lower manual-settings pane with a Copy button.

4. **Safe client installer (`macgit/Services/MCPClientInstaller.swift`, `macgitTests/MCPClientInstallerTests.swift`)**
   - Implemented detection, install, update, and remove using the running app's `Contents/Helpers/commit` binary (refusing App Translocation paths), reading only the `commit-plus` entry during detection, and performing atomic symlink-/permission-preserving JSON merges with one-time `.commitplus-backup` backups and strict rejection of non-JSON files.
   - Confirmed exact CLI flags via `--help` for installed CLIs on this Mac: `claude mcp add --scope user`, `claude mcp remove --scope user`, `codex mcp add`, `codex mcp remove`, and `code --add-mcp '{"name":...}'` (no VS Code remove flag; Remove explains manual removal in VS Code).

5. **Docs update (`../docs-page/features/agents-mcp.mdx`)**
   - Reorganized the guide to put **Connect from Settings (recommended)** first and **Manual setup** second, documenting both Settings → MCP switches and lazy repository binding.

### Exact test results

- `bash scripts/test-command-line.sh` (with 120 s timeout): **142 passed, 0 failed**
- `xcodebuild -project macgit.xcodeproj -scheme macgit -destination 'platform=macOS' -only-testing:macgitTests/AgentRequestCoordinatorIntegrationTests -only-testing:macgitTests/GitCheckpointIntegrationTests -only-testing:macgitTests/RepositoryCheckpointControllerTests -only-testing:macgitTests/RepositoryActionAuditStoreTests -only-testing:macgitTests/MCPClientInstallerTests test` (with 480 s timeout): **59 passed, 0 failed**:
  - `AgentRequestCoordinatorIntegrationTests`: **13 passed, 0 failed**
  - `GitCheckpointIntegrationTests`: **17 passed, 0 failed**
  - `MCPClientInstallerTests`: **7 passed, 0 failed**
  - `RepositoryActionAuditStoreTests`: **11 passed, 0 failed**
  - `RepositoryCheckpointControllerTests`: **11 passed, 0 failed**
- `mint validate` & `mint broken-links` in `../docs-page`: **passed** (0 errors, 0 broken links)
- `openspec validate add-agent-mcp-server --strict`: **valid**
- `git diff --check` (both `macgit` and `../docs-page`): **clean**

### Unconfirmed client CLI / config formats

- **GitHub Copilot CLI (`copilot`)** was not installed on this Mac (`command -v copilot` not found), so its exact CLI flags (`copilot mcp add commit-plus -- <helper> mcp` / `copilot mcp remove commit-plus`) and config file path (`~/.copilot/mcp-config.json`, `mcpServers["commit-plus"]`) follow design §9 and could not be verified via `copilot mcp --help`.
- **Gemini CLI (`gemini`)** was not installed on this Mac (`command -v gemini` not found); its config file path (`~/.gemini/settings.json`, `mcpServers["commit-plus"]`) follows design §9 without live CLI verification.
- Real client settings on this Mac were never modified or read by tests; `MCPClientInstallerTests` ran exclusively against temporary home directories and a fake command runner.
