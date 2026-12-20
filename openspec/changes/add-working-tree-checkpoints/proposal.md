# Proposal

## Why

Coding agents (Claude Code, Codex, and similar tools) now edit the working tree directly, often touching more files than asked, overwriting work in progress, or running destructive Git commands. Uncommitted work changed this way is lost today: Commit+'s undo only covers actions the app itself performs. Users need a way to see what the working tree looked like before an agent ran and to get it back (GitHub issue #94).

## What Changes

- Add **working-tree checkpoints**: point-in-time captures of a repository's working tree (tracked and untracked files, excluding ignored ones) and its index, stored as Git objects under a private ref namespace (`refs/commit-plus/checkpoints/`). Capturing a checkpoint never changes `HEAD`, branches, the index, stashes, or working files.
- **Manual checkpoints**: a window-scoped "Create Checkpoint" command (Repository menu, keyboard shortcut) with an optional label, meant to be used before starting an agent.
- **Automatic checkpoints**: while a repository window is open, Commit+ watches its working tree for changes it did not make, captures a baseline when the window opens, and captures a checkpoint whenever a burst of external changes settles (and periodically during long bursts). Identical states are not captured twice. Automatic checkpoints can be turned off globally and per repository.
- **Checkpoint timeline**: a window-scoped Checkpoints view listing checkpoints for the current worktree, newest first, with time, trigger (manual, automatic, before restore), label, branch, and diff statistics; selecting one shows its diff against the current working tree or against the previous checkpoint.
- **Restore**: restore the whole working tree or selected files from a checkpoint. Restore always captures a "before restore" checkpoint first and registers an undo entry, refreshes through `SyncState`, never moves `HEAD` or branches, and is refused while a merge, rebase, cherry-pick, or revert is in progress.
- **Retention**: automatic checkpoints are pruned by count and age; manual checkpoints are kept until deleted. Users can delete individual checkpoints.
- Available on all plans (not plan-gated). Settings are stored locally and are not synced.

## Capabilities

### New Capabilities
- `working-tree-checkpoints`: Capturing, listing, comparing, restoring, and pruning point-in-time snapshots of a repository's working tree and index, both on demand and automatically on external changes.

### Modified Capabilities
None.

## Impact

- New `GitStatusService+Checkpoint.swift` (capture, list, diff, restore, prune through existing `runGit` helpers); new checkpoint models.
- New working-tree change watcher (FSEvents) attached to open repository windows, following `RepositoryRootWatcher`'s patterns; coordination in a checkpoint controller owned by the repository window lifecycle.
- Undo: a new `GitUndoOperation` case for checkpoint restore, executed by `GitUndoExecutor`.
- UI: Repository menu commands routed via `RepositoryWindowCommandState` / window-scoped notifications, a Checkpoints view, reuse of the existing diff views, and a General/Advanced settings toggle plus a per-repository setting.
- Disk: checkpoint objects live in the repository's object database; pruned checkpoints are reclaimed by Git's normal garbage collection.
- No Firebase, synced-settings (`CloudSettingsDocument`), plan-matrix, or Repository AI changes. No new dependencies.
