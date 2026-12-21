# Proposal

## Why

Coding agents (Claude Code, Codex) work on repositories through raw shell commands. Commit+ already has safer operations (checkpoints, undo with precondition checks, protected-branch checks, an action audit), but agents cannot call them, and the user cannot see in Commit+ what an agent did. Issue #97 makes Commit+ the safety layer between the agent and the repository. It also delivers agent session labels, the item deferred from #94.

## What Changes

- The bundled `commit` command gets a `commit mcp` subcommand. It runs a Model Context Protocol server over stdio that Claude Code and Codex can register. The server is bound to the Git repository that contains its working directory and acts only on that repository's worktree.
- Read-only tools run inside the CLI, with bounded output, even when Commit+ is not running:
  - `status`
  - `diff`
  - `log`
- Checkpoint tools also run inside the CLI and use the same Git-object storage as the app:
  - `create_checkpoint`
  - `list_checkpoints`
- Mutating tools are forwarded to the running Commit+ app over a local socket that only the current user can reach. If Commit+ is not running, the CLI launches it in the background and opens the repository without activating it. The app runs these tools through its existing services, so they get the same checks, undo entries, audit records, and refresh as user actions:
  - `commit`
  - `restore_checkpoint`
  - `undo_last`
- `commit` refuses on a protected branch, on a detached or unborn `HEAD`, during an in-progress operation, and when no Git author is configured. Commit+ cannot show the agent its protected-branch dialog.
- Every mutation made through this channel is attributed to the agent session:
  - It appears in the repository's Audit tab with an **Agent** origin and the agent's name.
  - It appears in the repository window's undo stack, labeled with the agent's name.
- **Agent sessions.** When an agent connects, the MCP handshake gives its name. Commit+ captures an "Agent" checkpoint labeled, for example, "Before Claude Code session 14:05". Agent checkpoints and actions from that session carry the session label.
- **Settings → MCP.** This new settings section turns the MCP server on or off, controls whether clients may change repositories, and opens a **Connect a Client** sheet. The sheet adds Commit+ to Claude Code, Codex, Cursor, Visual Studio Code, GitHub Copilot CLI, Gemini CLI, Antigravity or OpenCode with one click, and shows the settings for doing it by hand. The `commit` command-line tool does not need to be installed.
- The feature is not plan-gated. It is available on Free and Pro.
- Docs: a new docs-page guide covers setting up Commit+ for agents.

## Capabilities

### New Capabilities

- `agent-integration`: The `commit mcp` server covers:
  - its repository binding
  - the read-only, checkpoint, and mutating tool contracts and their output limits
  - the app channel for mutations
  - the MCP server and repository-change switches
  - connecting clients from Settings
  - attribution of agent actions in the audit and undo stack
  - agent session identity

### Modified Capabilities

- `working-tree-checkpoints`:
  - A new "agent" checkpoint trigger, used at agent session start and for checkpoints agents create. Agent checkpoints are pruned like automatic ones.
  - Agents can create, list, and restore checkpoints.
  - The timeline shows the session label.

## Impact

- `command-line/CommitCommand.swift`:
  - Subcommand routing.
  - A new MCP server (JSON-RPC over stdio) in testable files under `command-line/`.
  - `scripts/build-command-line.sh` and `command-line/inputs.xcfilelist` gain the shared Git and checkpoint sources the CLI now compiles.
  - `scripts/test-command-line.sh` covers the new subcommand.
- App side:
  - A new agent request listener (Unix domain socket) started from the app delegate.
  - A coordinator that routes requests to the repository window, which owns the `GitUndoManager`, `SyncState`, and the protected-branch check.
- `GitStatusService` / `RepositoryActionAuditStore`:
  - A new `agent` audit origin with a client name.
  - The Audit tab shows an **Agent** pill.
- `RepositoryCheckpointController` / `WorkingTreeCheckpoint`:
  - A new `agent` trigger.
- Settings:
  - A new MCP section in the app settings, with a client installer that edits client settings only on request.
  - A local-only `UserDefaults` switches. They are not synced settings, so no Firestore rules change is needed.
- Docs: a new docs-page guide covering agent setup.
- No Firebase, synced-settings, or plan-matrix changes. No new third-party dependencies; the MCP protocol is implemented directly.
