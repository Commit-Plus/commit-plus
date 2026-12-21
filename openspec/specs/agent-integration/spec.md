# agent-integration Specification

## Purpose
Lets coding agents such as Claude Code and Codex work on a repository through Commit+ over the Model Context Protocol, so their reads, checkpoints and changes get the same safety checks, undo, audit attribution and refresh as the user's own actions.

## Requirements

### Requirement: Provide an MCP server over stdio
Commit+ SHALL include a Model Context Protocol server that clients start as `commit mcp` and talk to over standard input and output. It SHALL be usable from the copy inside the app, without installing the `commit` command-line tool. It SHALL write protocol messages only to standard output and diagnostics only to standard error.

#### Scenario: Registered in a client
- **WHEN** an MCP client starts the server in a repository folder and completes the initialize handshake
- **THEN** the client receives the server's tool list

#### Scenario: Command-line tool not installed
- **WHEN** the `commit` command-line tool is not installed and the user connects a client from Settings
- **THEN** the client can start the server and use its tools

### Requirement: Bind to one repository per session
The server SHALL bind each session to one Git worktree: the folder passed as an argument, otherwise the first workspace root reported by the client that is inside a Git repository, otherwise the working directory. When none of these is inside a Git repository, the server SHALL still complete the handshake, and every tool SHALL fail with a message asking the user to open a Git repository.

#### Scenario: Client reports its workspace
- **WHEN** a client starts the server in the home folder and reports a repository as its workspace root
- **THEN** the tools act on that repository

#### Scenario: Not a repository
- **WHEN** a client starts the server for a folder that is not inside a Git repository
- **THEN** the client shows the server as connected, tool calls return an error explaining that no repository is open, and no checkpoint is captured

### Requirement: Tools act only on the bound repository
Every tool SHALL operate only on the worktree the server is bound to. Path arguments SHALL be relative to that worktree, and the server SHALL reject any path that resolves outside it.

#### Scenario: Path outside the repository
- **WHEN** an agent calls a tool with the path `../other/file.txt`
- **THEN** the call fails with an error and no Git command is run

### Requirement: Read-only tools with bounded output
The server SHALL provide read-only `status`, `diff`, and `log` tools that work whether or not Commit+ is running. They SHALL never change the repository, take Git's index lock, or invoke external diff or text-conversion programs. Each SHALL limit its output and report when it was truncated.

#### Scenario: Status without the app
- **WHEN** Commit+ is not running and an agent calls `status`
- **THEN** the current branch and the staged, unstaged, untracked, and conflicted files are returned, and Commit+ is not launched

#### Scenario: Large diff
- **WHEN** an agent calls `diff` and the diff is larger than the output limit
- **THEN** the result contains the beginning of the diff and states that it was truncated

#### Scenario: Log limit
- **WHEN** an agent calls `log` with a count above the maximum
- **THEN** at most the maximum number of commits is returned

### Requirement: Checkpoint tools
The server SHALL provide `create_checkpoint` and `list_checkpoints`, which work whether or not Commit+ is running, and `restore_checkpoint`, which runs in Commit+. Checkpoints created or listed through these tools SHALL be the same checkpoints shown in the Commit+ timeline.

#### Scenario: Create a checkpoint without the app
- **WHEN** Commit+ is not running and an agent calls `create_checkpoint` with the label "Before refactor"
- **THEN** an agent checkpoint with that label is captured, its identifier is returned, and it appears in the timeline when Commit+ opens the repository

#### Scenario: List checkpoints
- **WHEN** an agent calls `list_checkpoints`
- **THEN** the worktree's checkpoints are returned newest first with identifier, time, trigger, label, and branch

### Requirement: Mutating tools run in Commit+
The `commit`, `restore_checkpoint`, and `undo_last` tools SHALL be executed by the Commit+ app, not by the command-line process. If Commit+ is not running, the server SHALL launch it without activating it and open the repository without bringing a window forward, then send the request. The channel SHALL accept connections only from processes of the same user. If the app does not respond in time, the tool SHALL fail with an error and make no change.

#### Scenario: App not running
- **WHEN** Commit+ is not running and an agent calls `commit`
- **THEN** Commit+ is launched in the background, opens the repository, performs the commit, and the result is returned to the agent

#### Scenario: App unavailable
- **WHEN** Commit+ cannot be launched or does not answer within the timeout
- **THEN** the tool returns an error saying Commit+ is required for this tool, and the repository is unchanged

### Requirement: Commit through Commit+
The `commit` tool SHALL create a commit from the staged changes, or from all changes when the agent asks for it, with the given message. It SHALL refuse when there is nothing to commit, when `HEAD` is detached or unborn, when a merge, rebase, cherry-pick, revert, or bisect is in progress, when no Git author is configured, or when the current branch is protected on its remote and the user has not turned off protected-branch warnings for the repository.

#### Scenario: Commit staged changes
- **WHEN** an agent calls `commit` with a message while changes are staged
- **THEN** a commit with that message is created, its hash is returned, and the repository window refreshes

#### Scenario: Protected branch
- **WHEN** an agent calls `commit` on a branch that is protected on its remote
- **THEN** the call fails with a message suggesting a new branch, and no commit is created

### Requirement: Undo the agent's last action
The `undo_last` tool SHALL undo the most recent undoable action in the repository window only if that action was made by the same agent session, using the same precondition checks as the app's Undo command.

#### Scenario: Undo the agent's commit
- **WHEN** an agent commits through `commit` and then calls `undo_last`
- **THEN** the commit is undone as if the user chose Undo, and the result names the undone action

#### Scenario: Last action is the user's
- **WHEN** the most recent undoable action was made by the user
- **THEN** `undo_last` fails with an explanation and nothing is undone

### Requirement: Agent actions are attributed
Every mutation made through the MCP server SHALL be recorded in the repository's action audit with an Agent origin and the agent's name, SHALL register an undo entry in the repository window labeled with the agent's name, and SHALL refresh the repository through the normal refresh flow.

#### Scenario: Audit shows the agent
- **WHEN** Claude Code commits through the MCP server
- **THEN** the repository's Audit tab lists the commit with an Agent pill naming Claude Code

#### Scenario: Undo from the app
- **WHEN** an agent restores a checkpoint through the MCP server
- **THEN** the user can undo the restore from the repository window like any other restore

### Requirement: The user can turn the MCP server off
Settings → MCP SHALL provide an MCP server setting, on by default and stored only on this Mac. When it is off, every tool SHALL fail with a message naming the setting, including in sessions that are already connected, and no session checkpoint SHALL be captured.

#### Scenario: Server turned off
- **WHEN** the user turns off the MCP server and a connected client calls `status`
- **THEN** the call fails with a message naming the setting

### Requirement: The user controls repository changes by clients
Settings → MCP SHALL provide a setting, on by default and stored only on this Mac, that allows clients to change repositories. When it is off, the mutating tools SHALL fail with a message naming the setting, including in sessions that are already connected, while read-only and checkpoint-creation tools keep working.

#### Scenario: Changes turned off
- **WHEN** the user turns off repository changes and a client calls `restore_checkpoint`
- **THEN** the call fails with a message naming the setting, and the repository is unchanged

### Requirement: Connect a client from Settings
Settings → MCP SHALL offer a Connect a Client sheet that lists the supported clients on this Mac, says how each one is configured, and adds Commit+ to a client for all of that client's projects with one click. The sheet SHALL show whether each client is not found, ready to install, installed, or installed with an outdated location, and SHALL let the user update or remove the entry. Selecting a client SHALL show its settings file and the configuration to add by hand.

#### Scenario: Install in one click
- **WHEN** the user clicks Install for Claude Code
- **THEN** Commit+ is added to Claude Code for all projects, and the row shows it as installed

#### Scenario: Client not found
- **WHEN** a supported client is not on this Mac
- **THEN** its row says it was not found, offers no Install button, and its manual settings can still be viewed

#### Scenario: App was moved
- **WHEN** a client is configured with a location that is not this copy of Commit+
- **THEN** the row offers Update, which replaces the location

#### Scenario: Install fails
- **WHEN** adding Commit+ to a client fails
- **THEN** the row explains why, and the manual settings remain available

### Requirement: Client settings are changed safely
Commit+ SHALL change a client's settings only when the user clicks Install, Update, or Remove, and SHALL change only its own entry. When a settings file cannot be read as valid settings, Commit+ SHALL leave it unchanged and point to the manual settings.

#### Scenario: Other servers are kept
- **WHEN** the user installs Commit+ in a client that already has other MCP servers and settings
- **THEN** those servers and settings are unchanged

#### Scenario: Invalid settings file
- **WHEN** a client's settings file is not valid JSON and the user clicks Install
- **THEN** the file is unchanged and the row reports the problem

### Requirement: Agent sessions are identified
Each connection of an MCP client SHALL form one agent session, named after the client the handshake reports, using a readable name for known clients such as Claude Code and Codex and the reported name otherwise. Checkpoints and mutations from that session SHALL carry the session's label.

#### Scenario: Known client
- **WHEN** Claude Code connects at 14:05
- **THEN** the session is labeled "Claude Code session 14:05"

#### Scenario: Unknown client
- **WHEN** a client reporting the name "my-agent" connects
- **THEN** the session is labeled with "my-agent"

### Requirement: Tool results never contain credentials
Tool results and error messages SHALL never contain credentials, tokens, or credential-bearing remote URLs.

#### Scenario: Remote with a token
- **WHEN** a remote URL contains a token and an agent calls a tool whose output would include it
- **THEN** the token is redacted in the result
