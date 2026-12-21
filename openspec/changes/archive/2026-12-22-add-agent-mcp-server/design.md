# Design

## Context

See proposal.md for motivation. Relevant current state:

- **The `commit` helper.** `commit` (`command-line/CommitCommand.swift`) is a separate binary that `scripts/build-command-line.sh` builds into `Commit+.app/Contents/Helpers/commit`, from an explicit list of app sources. It is installed as a symlink in `~/.local/bin`. Today it only resolves a repository root and opens it in the app through the `macgit://open-repository` URL (`RepositoryOpenRequest`). It finds its own app bundle, and so its bundle identifier and `UserDefaults` suite, by resolving its executable path.
- **Git work.** All Git work runs in `actor GitStatusService`. Checkpoint capture, listing and restore live in `GitStatusService+Checkpoint.swift`. Checkpoints are commits under `refs/worktree/commit-plus/checkpoints/`, and their metadata lives in commit-message trailers (`WorkingTreeCheckpoint`).
- **Undo.** Undo is per repository window: `MainWindowView` owns a `GitUndoManager`. The protected-branch check (`ProtectedBranchCommitController.authorize`) needs the window's `RepoSettings`, provider credentials and `SyncState`.
- **Audit.** The action audit records mutating Git commands from `GitStatusService`'s process layer into a per-process SQLite file. Each record has an origin of `user` or `system`. That work is the `repository-action-audit` change, which is implemented but not archived, so `git-action-audit` is not yet a main spec. The attribution requirement therefore lives in `agent-integration`.
- **Repository AI.** Repository AI validates mutations through `RepositoryAIMutationPolicy`, with its planning context assembled by `RepositoryAIMutationContextProvider`.
- **Sandbox.** The app is not sandboxed.

## Goals / Non-Goals

**Goals:**

- Read-only and checkpoint-creation tools work with Commit+ closed. Mutations always run in the app, so undo, audit and refresh stay consistent.
- One implementation of each Git behavior. The CLI compiles the same `GitStatusService` sources the app uses rather than duplicating them.
- No third-party MCP SDK. The protocol subset (initialize, `tools/list`, `tools/call`, ping, notifications) is small and implemented directly.

**Non-Goals:**

- These are listed as "Later" in #97:
  - native confirmation prompts for risky tool calls
  - Claude Code hooks
  - HTTP or remote MCP transport
- Arbitrary Git commands, staging individual hunks, push, pull or fetch tools.
- Agents choosing a different repository than the one the server is bound to.

## Decisions

### 1. MCP server in the CLI, over stdio

`commit mcp [<folder>]` serves newline-delimited JSON-RPC 2.0 on stdin/stdout.

- It answers `initialize` with the client's requested protocol version when it is one we support (2025-06-18, 2025-03-26), and otherwise with our latest.
- It advertises `tools` only.
- Each tool returns `content` (text) plus `structuredContent` (JSON).

The protocol code lives in new files under `command-line/` (`MCPServer.swift`, `MCPTools.swift`). They take injectable I/O and an injectable tool backend, so `scripts/test-command-line.sh` can drive a full handshake and tool calls against a temporary repository.

Alternatives considered:

- A separate `commit-mcp` binary. Rejected: it means more install surface for no gain.
- Hosting MCP inside the app over HTTP. Rejected: it needs the app running even for reads, and it is awkward to register in Claude Code and Codex.

### 2. The CLI compiles `GitStatusService` for reads and checkpoints

`build-command-line.sh` and `inputs.xcfilelist` add:

- `GitStatusService.swift`
- `GitStatusService+Checkpoint.swift`
- `WorkingTreeCheckpoint.swift`
- their dependency closure: `GitError`, `GitCommandRunning`, `GitLFSRuntime`, `GitCommandLogStore`, `RepositoryActionAudit` and its store types, `BranchListCache`, and whatever else a trial `swiftc -typecheck` reports (it currently reports about eight missing types)

Status, diff, log, capture and list then go through the exact app code paths, with `statusReadEnvironment`, `--no-optional-locks` and no external diff or textconv.

Where a dependency drags in app-only types such as SwiftUI or Firebase, we cut it at the seam, for example by moving a protocol or a model into its own file. We do not reimplement it.

In the CLI, audit recording is disabled: the store is never opened, and the CLI only reads. Audit rows come from the app.

Alternative considered: a minimal separate Git runner in the CLI. Rejected because checkpoint capture (temporary index, untracked size limit, trailers) must match byte for byte with the app.

### 3. App channel: a Unix domain socket owned by the app

The new `AgentRequestServer` is started from the app delegate.

- **Where it listens.** It listens on `~/Library/Application Support/<bundle id>/Agent/agent.sock`. The directory is mode 0700 and the socket 0600. Including the bundle id keeps Debug and Release builds separate, and the CLI targets its own app.
- **Who may connect.** Each connection is accepted only when `getpeereid` returns the app's own uid.
- **Protocol.** There is one JSON request and one JSON response per connection, newline-terminated, with a size cap. Each request carries:
  - the protocol version
  - the worktree root
  - the session id and label
  - the tool name and arguments
- **When the app is not running.** If the connection is refused, the CLI:
  1. launches its app with `NSWorkspace.OpenConfiguration(activates: false, addsToRecentItems: false)`
  2. passes `macgit://open-repository?path=…&background=1`
  3. retries the connection for up to 20 seconds

Alternatives considered:

- XPC. Rejected: it requires a Mach service registered through launchd, which an unsandboxed app plus a symlinked helper cannot do simply.
- A loopback TCP port. Rejected: any local process could reach it, and it would need a token file.
- Distributed notifications. Rejected: they have no replies.

### 4. Routing requests to the repository window

A new `@MainActor AgentRequestCoordinator` (in `macgit/App/`) keeps a registry from worktree root path to handler.

- Each `MainWindowView` registers on appear and unregisters on disappear, through a new `MainWindowView+AgentRequests.swift` extension. This mirrors how window-scoped commands filter on their own window.
- The handler runs in the window's context, so it has the window's `GitUndoManager`, `SyncState`, `RepoSettings` and checkpoint controller.
- If no window is registered for the root, the coordinator opens the repository through the existing open-repository flow. With `background=1`, it orders the window in without activating the app, then waits up to 10 seconds for the registration.

Tool handling:

- **`commit`**
  - Builds a `RepositoryAIMutationPlanningContext` and validates it with `RepositoryAIMutationPolicy` (author, detached or unborn `HEAD`, in-progress operations).
  - Runs the protected-branch check in a non-interactive mode. A new `ProtectedBranchCommitController.checkNonInteractive(...)` returns `.protected` instead of showing the sheet.
  - Commits through the same `GitStatusService` call the commit panel uses.
  - Registers the same undo entry as a user commit.
- **`restore_checkpoint`**
  - Calls the existing `RepositoryCheckpointController` restore path, which captures Before Restore, registers undo and refreshes. The confirmation dialog is skipped.
  - A banner in the window states that the agent restored the checkpoint, with an Undo button.
- **`undo_last`**
  - Pops the window's `GitUndoManager` only when the top entry's `actor` equals the session id.

Every handler ends with the normal `SyncState.refresh` and `.repositoryDidChange` notification.

### 5. Attribution

- **Audit.** `RepositoryActionAuditOrigin` gains `agent`, and audit rows gain a nullable `actor_name` column. This is a session database recreated per process, so no migration is needed.
  - The coordinator runs each request inside a task-local `RepositoryActionAudit.$agentActor`, in the same way as `$isSuppressed`. Every Git command the request triggers is therefore recorded with origin `agent` and the session label.
  - The Audit tab shows an **Agent** pill with the agent name.
- **Undo.** `GitUndoEntry` gains an optional `actor: GitUndoActor?` (session id and display name). The Undo menu label is prefixed with the agent name, for example "Undo Claude Code: Commit".

### 6. Sessions and session checkpoints

The session is created at `initialize`:

- **id:** a UUID.
- **label:** `"<display name> session HH:mm"`, using the local time format.
- **display name:** mapped from `clientInfo.name` (`claude-code` → Claude Code, `codex-mcp-client` and other `codex*` names → Codex), falling back to the reported name, which is sanitized and at most 40 characters.

After `notifications/initialized`, the CLI captures the session checkpoint in the background, only if automatic checkpoints are enabled for the repository. That depends on:

- the per-repository git config `commitplus.checkpoints.automatic`
- otherwise, the global setting read from the app's `UserDefaults` suite

The new trigger `agent` gets:

- display name "Agent"
- an icon
- `isAutoPrunable = true`

A new trailer `Checkpoint-Session: <label>` stores the session, so the timeline can show it. Unknown triggers and trailers in older app versions already fall back gracefully; this is verified in a task.

`create_checkpoint` from an agent also uses the `agent` trigger. That keeps agent checkpoints under retention, so agents cannot pile up permanent checkpoints.

When the app is running, the CLI sends a best-effort `checkpointsChanged` request on the socket, so an open timeline reloads at once.

### 7. Repository binding

A one-click install registers the server for every project of a client, so it is also started in folders that are not repositories. Exiting there would show up as a failed server, so binding is lazy and never ends the process.

Order: explicit folder argument, then `roots/list` when the client advertises the `roots` capability (first `file://` root inside a repository; 5 s timeout), then the working directory. Roots come before the working directory because GUI editors may start servers in the home folder. The binding is resolved once after `notifications/initialized` and then kept; the session checkpoint and tool calls wait for it. If no repository is found, the next tool call tries again.

This needs server-to-client requests in `MCPServer`: outgoing ids, and matching of responses while other messages keep being read.

### 8. Settings → MCP

The Agents section becomes **MCP** (`MCPSettingsView`), with local `UserDefaults` keys that are not in `AppSettingsSnapshot` or `CloudSettingsDocument`, so no Firestore rules change is needed:

- **MCP server** (`mcpServerEnabled`, default on). The CLI reads it from the app's suite on every tool call; the app checks it again for mutations.
- **Clients**, with a **Connect a Client…** button that opens the sheet.
- **Allow clients to change repositories** (`agentChangesAllowed`, default on).
- A footer that points to the Audit tab for activity. A **Status** row says whether the app channel is running. It says "stdio" instead of a port, because the server opens none.

The section is not plan-gated.

### 9. Connect a Client sheet

`MCPClientInstaller` (`macgit/Services/`) owns detection, install, update and remove behind an injectable command runner and home folder. `ConnectMCPClientSheet` only presents its state.

The registered command is the absolute path of `Contents/Helpers/commit` in the running app, with `mcp` as its argument, under the name `commit-plus`. This removes the dependency on the installed `commit` command. An entry with another path is "outdated". Installing is refused while the app runs from an App Translocation path, with a hint to move it to Applications.

| Client | Method |
|--------|--------|
| Claude Code | `claude mcp add --scope user commit-plus -- <helper> mcp` |
| Codex | `codex mcp add commit-plus -- <helper> mcp` |
| Cursor | merge into `~/.cursor/mcp.json` |
| Visual Studio Code | `code --add-mcp <json>`, with `${workspaceFolder}` as `cwd`; no removal command, so Remove explains how to do it in VS Code |
| GitHub Copilot CLI | `copilot mcp add commit-plus -- <helper> mcp` |
| Gemini CLI | merge into `~/.gemini/settings.json` |
| Antigravity (app and `agy`) | merge into `~/.gemini/config/mcp_config.json` |
| OpenCode 1 and 2 | `opencode2` or `opencode` `mcp add --global commit-plus -- <helper> mcp`; no remove command, so Remove edits `~/.config/opencode/opencode.json` |

- **Claude Desktop is left out.** It has no project folder, so the server could not know which repository to use.
- **Finding tools.** GUI apps get a minimal `PATH`, so the installer looks in the usual folders (`~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin`, inside VS Code's app bundle) and then the login shell's `PATH`. Commands run with argument arrays, never through a shell string, and with a timeout.
- **JSON merge.** Parse, set only `mcpServers["commit-plus"]`, keep a one-time backup next to the file, write atomically, and preserve permissions and symlinks. Files that are not plain JSON are left alone.
- **Icons.** Reuse the Claude, ChatGPT, Gemini and Copilot assets already in the app, and SF Symbols for the rest.

### 10. Output limits and redaction

| Tool | Limit |
|------|-------|
| `status` | 500 entries |
| `diff` | 200 KB, with a truncation flag |
| `log` | 50 commits by default, at most 200 |
| `list_checkpoints` | 100 |

Remote URLs in any output pass through the existing credential sanitizer, `GitCommandLogStore`'s argument redaction.

## Risks / Trade-offs

- **The CLI dependency closure grows.** It may pull in a large part of the app and slow the build phase. → Cut seams instead of compiling UI code. If the closure exceeds about 30 files, reconsider routing checkpoint capture through the app when it is running.
- **Background window opening can still activate the app.** SwiftUI `openWindow` may bring the app to the front. → Accept a visible window in the background. Verify manually, and if needed open the window with `orderBack` through the AppKit window.
- **Stale socket file after a crash.** → The app unlinks and rebinds at launch. The CLI treats `ECONNREFUSED` as "app not running".
- **Two app builds installed.** The CLI targets the app it is bundled in, by bundle id, so a Debug CLI never talks to a Release app.
- **An agent restores without a prompt.** → Restore always captures Before Restore and is undoable. Users can turn off agent changes. A native confirmation is planned as a later step.
- **Protected-branch check needs the network.** → Use the same timeout as the interactive check. If the provider check fails, the commit proceeds, as it does for the user today.

- **A client changes its command or file format.** → Failures are reported in the row and the manual settings stay available. Each client is one small definition.
- **The app is moved or deleted after installing.** → The entry becomes outdated; the sheet offers Update.

## Migration Plan

- Additive. Older apps ignore the `agent` trigger and the `Checkpoint-Session` trailer; this is verified with a test that parses an agent checkpoint.
- Users with the CLI installed get `commit mcp` after updating. The symlink points into the app bundle.
- Rollback: remove the subcommand. Existing agent checkpoints are pruned by retention.
