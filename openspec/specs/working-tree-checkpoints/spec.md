# working-tree-checkpoints Specification

## Purpose
Protects uncommitted work from changes made outside Commit+, such as by coding agents, by keeping point-in-time checkpoints of a repository's working tree and index that the user can inspect and restore.

## Requirements

### Requirement: Capture checkpoints without side effects
The application SHALL capture a checkpoint containing the content of every tracked and untracked file in the working tree (excluding ignored files) and the state of the index, without changing `HEAD`, branches, tags, stashes, the index, working files, or reflogs of branches.

#### Scenario: Checkpoint of a dirty working tree
- **WHEN** a checkpoint is captured while the repository has staged changes, unstaged changes, and new untracked files
- **THEN** the checkpoint records all of them, and `git status`, `HEAD`, the stash list, and every branch are unchanged afterwards

#### Scenario: Ignored files are excluded
- **WHEN** a checkpoint is captured and the working tree contains files matched by `.gitignore`
- **THEN** those files are not part of the checkpoint

#### Scenario: Very large untracked files
- **WHEN** an untracked file exceeds the checkpoint size limit
- **THEN** the checkpoint is still captured without that file, and the checkpoint lists the file as skipped

#### Scenario: Repository without commits
- **WHEN** a checkpoint is captured in a repository that has no commits yet
- **THEN** the checkpoint is captured and can be restored like any other

### Requirement: Checkpoints stay local and private to the app
The application SHALL store checkpoints inside the repository's own Git data under a namespace that is not a branch, tag, or remote-tracking ref, and SHALL never push checkpoints to any remote.

#### Scenario: Normal push
- **WHEN** the user pushes a branch from Commit+ while checkpoints exist
- **THEN** no checkpoint is sent to the remote

#### Scenario: Branch and tag lists
- **WHEN** checkpoints exist
- **THEN** they do not appear as branches, tags, or stashes anywhere in the application

### Requirement: Create a checkpoint on demand
The application SHALL let the user create a checkpoint of the current repository window's worktree, with an optional label, from the Repository menu, a keyboard shortcut, and a repository header button that the user can hide.

#### Scenario: Manual checkpoint with label
- **WHEN** the user chooses Create Checkpoint and enters the label "Before agent run"
- **THEN** a manual checkpoint with that label appears at the top of the timeline

#### Scenario: Header button
- **WHEN** the user clicks Checkpoint in the repository header
- **THEN** the Create Checkpoint sheet opens for that window's repository

#### Scenario: Command targets the key window
- **WHEN** two repository windows are open and the user creates a checkpoint
- **THEN** only the repository of the key window receives the checkpoint

### Requirement: Capture checkpoints automatically on external changes
While automatic checkpoints are enabled and a repository window is open, the application SHALL capture a baseline checkpoint when the window opens and a checkpoint each time working-tree changes it did not make settle, plus at a bounded interval during continuous changes.

#### Scenario: Agent edits files
- **WHEN** an external process modifies several files in an open repository and then stops writing for the settle period
- **THEN** an automatic checkpoint of the resulting state is captured, and the previous checkpoint still holds the state from before the edits

#### Scenario: Long-running external changes
- **WHEN** external changes continue without a pause for longer than the maximum interval
- **THEN** at least one automatic checkpoint is captured during that period

#### Scenario: Changes made by Commit+ itself
- **WHEN** the working tree changes because of an action performed by Commit+
- **THEN** that change alone does not trigger an automatic checkpoint

#### Scenario: Changes only inside ignored paths or the Git directory
- **WHEN** only ignored files or files inside the Git directory change
- **THEN** no automatic checkpoint is captured

### Requirement: Capture checkpoints after external Git commands
While automatic checkpoints are enabled, the application SHALL watch `HEAD` and its reflog and, when a Git command not run by Commit+ (reset, checkout, rebase, merge, or pull) replaces working-tree files, SHALL capture an "after Git command" checkpoint labeled with that command without waiting for the normal settle period, and SHALL point the user to the previous checkpoint.

#### Scenario: External hard reset
- **WHEN** a terminal runs `git reset --hard` in an open repository
- **THEN** an "after Git command" checkpoint labeled with the reset is captured, and the previous checkpoint still holds the files from before the reset

#### Scenario: Git commands run by Commit+
- **WHEN** Commit+ itself checks out a branch or resets
- **THEN** no "after Git command" checkpoint is captured

#### Scenario: Commands that do not rewrite files
- **WHEN** an external `git commit` moves `HEAD`
- **THEN** no "after Git command" checkpoint is captured

### Requirement: Do not duplicate identical checkpoints
The application SHALL NOT capture an automatic checkpoint when the working tree and index are identical to the most recent checkpoint of the same worktree.

#### Scenario: No net change
- **WHEN** external changes settle and the resulting state equals the latest checkpoint
- **THEN** no new checkpoint is added

### Requirement: Control automatic checkpoints
The application SHALL provide a global setting, enabled by default, and a per-repository override to turn automatic checkpoints off; these settings SHALL be stored only on this Mac. Manual checkpoints SHALL remain available when automatic checkpoints are off.

#### Scenario: Disabled for one repository
- **WHEN** the user turns automatic checkpoints off for a repository
- **THEN** external changes in that repository no longer create checkpoints, while other repositories still do

#### Scenario: Disabled globally
- **WHEN** the user turns automatic checkpoints off globally
- **THEN** no automatic checkpoints are captured in any repository, and Create Checkpoint still works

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

### Requirement: Compare checkpoints
The application SHALL show the file-level diff between a selected checkpoint and the current working tree, the previous checkpoint, or any other checkpoint of the same worktree, chosen from a single menu.

#### Scenario: Compare with current working tree
- **WHEN** the user selects a checkpoint and chooses to compare with the working tree
- **THEN** the changed files and their diffs between the checkpoint and the current working tree are shown

#### Scenario: Compare with previous checkpoint
- **WHEN** the user selects a checkpoint that has an earlier checkpoint
- **THEN** the user can view what changed between the two

#### Scenario: Compare two arbitrary checkpoints
- **WHEN** the user selects a checkpoint and chooses another checkpoint in the comparison menu
- **THEN** the diff from the older of the two to the newer one is shown

### Requirement: Restore from a checkpoint
The application SHALL restore either all files or selected files of the working tree to their content in a checkpoint, creating files that existed in it and deleting files that did not exist in it within the restored scope, without moving `HEAD` or any branch.

#### Scenario: Restore everything
- **WHEN** the user restores all files from a checkpoint after an agent modified, created, and deleted files
- **THEN** modified files have their checkpoint content, deleted files are recreated, files created after the checkpoint are removed, and `HEAD` is unchanged

#### Scenario: Restore selected files
- **WHEN** the user restores only two files from a checkpoint
- **THEN** only those two paths change in the working tree

#### Scenario: Restore the index for a full restore
- **WHEN** the user restores all files and `HEAD` is the same commit as when the checkpoint was captured
- **THEN** the staged state is also restored to the checkpoint's index

#### Scenario: HEAD has moved since the checkpoint
- **WHEN** the user restores all files from a checkpoint captured on a different `HEAD`
- **THEN** the application warns that only working files will be restored, and the index is left unchanged if the user continues

### Requirement: Make restore safe and undoable
Before restoring, the application SHALL ask for confirmation and capture a "before restore" checkpoint; after a successful restore it SHALL register an undo entry that returns to the pre-restore state and refresh the repository through the normal refresh flow.

#### Scenario: Undo a restore
- **WHEN** the user restores from a checkpoint and then chooses Undo
- **THEN** the working tree returns to its state immediately before the restore

#### Scenario: Restore is cancelled
- **WHEN** the user cancels the confirmation
- **THEN** nothing in the repository changes and no checkpoint is captured

### Requirement: Refuse restore during in-progress operations
The application SHALL refuse to restore while a merge, rebase, cherry-pick, revert, or bisect is in progress, and SHALL explain why.

#### Scenario: Rebase in progress
- **WHEN** the user tries to restore while a rebase is in progress
- **THEN** the restore is refused with a message asking the user to finish or abort the rebase first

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

### Requirement: Retention depends on the plan
The application SHALL keep automatic checkpoints for 6 hours and at most 200 per worktree on Free, and for 3 days and at most 1,000 per worktree on Pro. While the plan is not yet known, it SHALL apply the Pro retention.

#### Scenario: Free plan retention
- **WHEN** an automatic checkpoint on a Free plan is older than 6 hours
- **THEN** it is pruned at the next automatic capture, while manual checkpoints are kept

#### Scenario: Plan still loading
- **WHEN** the app prunes checkpoints before a Pro account's plan has loaded
- **THEN** it keeps automatic checkpoints up to 3 days old

### Requirement: Checkpoint failures do not block the user
The application SHALL treat a failed automatic checkpoint as non-fatal: it SHALL not interrupt the user with a modal, SHALL record the failure where the user can see it, and SHALL keep working normally.

#### Scenario: Capture fails because the repository is locked
- **WHEN** an automatic checkpoint cannot be captured because another Git process holds a lock
- **THEN** the application retries later without showing a blocking alert, and other repository features keep working

### Requirement: Capture a checkpoint when an agent session starts
While automatic checkpoints are enabled for the repository, the application SHALL capture an "agent" checkpoint when an agent connects through the Commit+ MCP server, labeled "Before <session label>", even when the working tree equals the latest checkpoint, so the user can return to the state from before that agent ran.

#### Scenario: Claude Code connects
- **WHEN** Claude Code starts a session in an open repository at 14:05
- **THEN** a checkpoint labeled "Before Claude Code session 14:05" with the agent trigger appears in the timeline

#### Scenario: Automatic checkpoints turned off
- **WHEN** automatic checkpoints are off for the repository and an agent connects
- **THEN** no checkpoint is captured for the session, and the agent can still create checkpoints with `create_checkpoint`
