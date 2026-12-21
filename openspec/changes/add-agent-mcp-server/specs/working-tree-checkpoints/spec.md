## ADDED Requirements

### Requirement: Capture a checkpoint when an agent session starts
While automatic checkpoints are enabled for the repository, the application SHALL capture an "agent" checkpoint when an agent connects through the Commit+ MCP server, labeled "Before <session label>", even when the working tree equals the latest checkpoint, so the user can return to the state from before that agent ran.

#### Scenario: Claude Code connects
- **WHEN** Claude Code starts a session in an open repository at 14:05
- **THEN** a checkpoint labeled "Before Claude Code session 14:05" with the agent trigger appears in the timeline

#### Scenario: Automatic checkpoints turned off
- **WHEN** automatic checkpoints are off for the repository and an agent connects
- **THEN** no checkpoint is captured for the session, and the agent can still create checkpoints with `create_checkpoint`

## MODIFIED Requirements

### Requirement: Show a checkpoint timeline
The application SHALL show, per repository window, the checkpoints of that window's worktree, newest first, with capture time, trigger (manual, automatic, after Git command, agent, or before restore), label, branch at capture time, and changed-file and line statistics relative to the previous checkpoint. Checkpoints created by an agent through the MCP server SHALL use the agent trigger and show the agent session that created them.

#### Scenario: Opening the timeline
- **WHEN** the user opens Checkpoints in a repository window
- **THEN** the checkpoints for that worktree are listed newest first with their metadata

#### Scenario: Linked worktrees are separated
- **WHEN** the repository has linked worktrees that each have checkpoints
- **THEN** each window shows only the checkpoints captured for its own worktree

#### Scenario: Checkpoint created by an agent
- **WHEN** Codex creates a checkpoint labeled "Before refactor" through the MCP server
- **THEN** the timeline shows it as an agent checkpoint labeled "Before refactor" with the Codex session it came from

### Requirement: Prune and delete checkpoints
The application SHALL automatically prune automatic, after-Git-command, agent, and before-restore checkpoints older than the retention age or beyond the retention count per worktree, SHALL keep manual checkpoints created by the user until the user deletes them, and SHALL let the user delete any checkpoint.

#### Scenario: Retention count exceeded
- **WHEN** a new automatic checkpoint makes the worktree exceed the retention count
- **THEN** the oldest automatic checkpoints are removed until the count is within the limit, and manual checkpoints are kept

#### Scenario: User deletes a checkpoint
- **WHEN** the user deletes a checkpoint from the timeline after confirming
- **THEN** it no longer appears in the timeline

#### Scenario: Checkpoints created by agents are pruned
- **WHEN** an agent checkpoint is older than the plan's retention age
- **THEN** it is pruned like an automatic checkpoint
