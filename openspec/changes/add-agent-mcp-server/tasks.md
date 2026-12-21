# Tasks

## 1. Share Git and checkpoint code with the CLI

- [x] 1.1 Run a trial `swiftc -typecheck` of `GitStatusService.swift`, `GitStatusService+Checkpoint.swift` and `WorkingTreeCheckpoint.swift` with the current CLI sources, and list the missing types
- [x] 1.2 Split app-only dependencies at their seams (move protocols and models into their own files) so that the dependency closure compiles without SwiftUI or Firebase; keep app behavior unchanged
- [x] 1.3 Add the closure to `scripts/build-command-line.sh`, `command-line/inputs.xcfilelist` and `scripts/test-command-line.sh`, and keep audit recording off in the CLI (never open the audit store)
- [x] 1.4 Build the app (Debug) and confirm that the helper binary builds and `commit <folder>` still opens a repository

## 2. Checkpoint model: agent trigger and session

- [x] 2.1 Add the `agent` trigger to `WorkingTreeCheckpoint.Trigger` (display name "Agent", icon, auto-prunable) and a `Checkpoint-Session` trailer that is parsed into an optional session label
- [x] 2.2 Show the session label and the agent trigger tint in `WorkingTreeCheckpointsView`
- [x] 2.3 Tests: round-trip of trailers, pruning of agent checkpoints, and graceful parsing of an unknown trigger (`GitCheckpointIntegrationTests`, `RepositoryCheckpointControllerTests`)

## 3. MCP server in the `commit` command

- [x] 3.1 Route subcommands in `CommitCommand.swift` (`mcp`, existing open behavior, `--help` listing `mcp`)
- [x] 3.2 `MCPServer.swift`: newline-delimited JSON-RPC 2.0 over injectable I/O; `initialize` with protocol version negotiation, `notifications/initialized`, `ping`, `tools/list`, `tools/call`; errors for unknown methods; logs only to stderr
- [x] 3.3 Session identity from `clientInfo.name` (Claude Code, Codex, otherwise the sanitized name) and the label "<name> session HH:mm"
- [x] 3.4 Bind the server to the repository from the working directory or argument, and reject paths that resolve outside the worktree
- [x] 3.5 Read-only tools `status`, `diff` (staged/unstaged/path), `log`, using `GitStatusService` with the output limits from design §8, truncation flags and redaction of remote URLs
- [x] 3.6 `create_checkpoint` and `list_checkpoints` in the CLI, plus the session checkpoint after `initialized` when automatic checkpoints are enabled (per-repository git config, then the app's `UserDefaults` suite)
- [x] 3.7 Tests in `command-line/Tests.swift`: handshake, tool list, `status`/`diff`/`log` on a temporary repository, truncation, path escape refused, session label mapping, `create_checkpoint` and `list_checkpoints`

## 4. App channel

- [x] 4.1 `AgentRequestServer`: a Unix domain socket under `Application Support/<bundle id>/Agent/` (directory 0700, socket 0600), unlink of a stale socket at launch, `getpeereid` uid check, one request per connection with a size cap; started and stopped from the app delegate
- [x] 4.2 Shared request and response models (`AgentRequest`, `AgentResponse`) compiled into both the app and the CLI
- [x] 4.3 CLI client: connect; if the app is not running, launch it without activating, with `macgit://open-repository?…&background=1`; retry for 20 s; clear error when unavailable
- [x] 4.4 Background open: handle `background=1` in the open-repository flow so that the window opens without activating the app

## 5. Mutations in the repository window

- [x] 5.1 `AgentRequestCoordinator` with a registry from worktree root to window handler; `MainWindowView+AgentRequests.swift` registers and unregisters per window; open the repository and wait for registration when no window is open
- [x] 5.2 Check the local `agentChangesAllowed` setting (default on) for every mutating tool
- [x] 5.3 `commit`: validate with `RepositoryAIMutationPolicy` (author, detached/unborn, in-progress), a non-interactive protected-branch check (`ProtectedBranchCommitController`), commit (staged or all), the same undo entry as a user commit, refresh
- [x] 5.4 `restore_checkpoint` (all or selected paths) through `RepositoryCheckpointController` without the dialog, with Before Restore, undo, refresh, and a window banner naming the agent
- [x] 5.5 `undo_last`: undo only when the top `GitUndoManager` entry belongs to the same session; otherwise fail with an explanation
- [x] 5.6 `checkpointsChanged` notification from the CLI reloads an open timeline
- [x] 5.7 Integration tests (`AgentRequestCoordinatorIntegrationTests`, temporary repositories): commit and undo by the same session, refusal on a detached HEAD and during a rebase, undo refused for a user entry, restore with undo, mutations refused when the setting is off

## 6. Attribution

- [x] 6.1 `RepositoryActionAuditOrigin.agent`, an `actor_name` column, and the task-local `RepositoryActionAudit.$agentActor` applied by the coordinator; an Agent pill with the name in the Audit tab
- [x] 6.2 `GitUndoEntry.actor` and Undo/Redo menu labels prefixed with the agent name
- [x] 6.3 Tests: `RepositoryActionAuditStoreTests` (agent origin and name), undo actor labels

## 7. Settings and docs

- [x] 7.1 `AgentSettingsView` in Settings: the agent-changes switch, copyable Claude Code command and Codex `config.toml` snippet with the absolute install path, a hint when the command-line tool is not installed
- [x] 7.2 docs-page: new "Agents (MCP)" guide (setup for Claude Code and Codex, tool list, what runs without the app, attribution, the switch), linked from the checkpoints page; `mint validate` and `mint broken-links`

## 8. MCP settings and one-click client setup

- [x] 8.1 Lazy repository binding in `MCPServer` (argument, client `roots/list`, working directory); the server stays up outside a repository and tools return a clear error
- [x] 8.2 `mcpServerEnabled` switch, checked on every tool call in the CLI and for mutations in the app
- [x] 8.3 Replace the Agents section with `MCPSettingsView` (MCP server, Clients with Connect a Client…, Allow clients to change repositories, Audit tab footer); remove the snippets and the command-line tool warning
- [x] 8.4 `MCPClientInstaller`: detect, install, update and remove for the clients in design §9, using the helper inside the running app; safe JSON merge
- [x] 8.5 `ConnectMCPClientSheet`: client list with status and Install/Update/Remove, manual settings for the selected client, inline errors
- [x] 8.6 Tests: binding order and no-repository behavior in `command-line/Tests.swift`; `MCPClientInstallerTests` with a temporary home folder and a fake command runner (never the real client settings)
- [x] 8.7 Update the docs-page guide: connecting from Settings first, manual setup second
- [x] 8.8 Status row in Settings → MCP; OpenCode support; settings file, command and configuration in the Connect a Client sheet

## 9. Validation

- [x] 9.1 `bash scripts/test-command-line.sh`
- [x] 9.2 XCTest: `-only-testing:macgitTests/AgentRequestCoordinatorIntegrationTests`, `GitCheckpointIntegrationTests`, `RepositoryCheckpointControllerTests`, `RepositoryActionAuditStoreTests`, `MCPClientInstallerTests`
- [ ] 9.3 Manual end-to-end check with Claude Code and with Codex: connect each from Settings → MCP, call each tool with the app closed and with it open, confirm the session checkpoint, the Agent pill in the Audit tab, Undo labels, and the background launch without activation
- [ ] 9.4 Manual UI review of the MCP settings section, the Connect a Client sheet, the agent banner and the agent checkpoint rows in the timeline
- [x] 9.5 `openspec validate add-agent-mcp-server --strict` and `git diff --check`

## Workflow follow-up

- Close GitHub issue #97 after the change is implemented, documented and released.
- Archive this change with `/opsx:archive` after validation.
