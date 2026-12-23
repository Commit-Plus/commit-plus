## Context

Hunk staging, patch-based undo, checkpoints' transient working-tree snapshots, reference comparison and the AI provider registry already exist. The Worktree Dashboard set the pattern for a per-repository auxiliary window with a controller, gating and undo on the opener's `GitUndoManager`.

## Decisions

### One immutable diff
A review compares a base with `captureTransientWorkingTreeSnapshot`: HEAD for uncommitted changes, the merge base for a branch. It includes staged, unstaged and untracked files and cannot change while being read. Accept, reject, marks, risks, split and AI all refer to units of this diff.

### Units
A unit is one `-U3` hunk of a modified text file, or a whole file when hunks cannot be applied alone: added, deleted, renamed, copied, binary, mode or type change, submodule, not valid UTF-8, or truncated. Raw patch text is kept so nothing is rebuilt from display lines. A unit id is a SHA-256 of path, kind, body and an occurrence number, without line numbers, so it survives edits elsewhere and disappears when its content changes.

### Accept and reject
- Accept applies the hunk to the index, or stages the whole file. Undo uses the existing `applyPatch` and `stageFiles` entries.
- A hunk is accepted when the HEAD-to-index diff has the same unit. If a file's staged content is not a set of these units, the file is "partly staged" and only file actions are offered.
- Reject reverses the hunk in the working tree, or discards the file through the file undo snapshots File Status uses. Accepted units must be unaccepted first.
- Before a file is discarded, the paths are compared with the reviewed snapshot; a changed file is refused.
- Branch reviews are read-only.

### Split
Units are assigned to ordered groups. The tree for commit *k* is always built from the original HEAD plus the units of groups 1…*k*, in a temporary index: hunks through `git apply --cached`, whole files through `update-index --index-info` from the snapshot. No patch ever depends on an earlier one's offsets. Each tree is loaded in the real index and committed with the normal `commit` call, so hooks, signing and identity apply. Files on disk are never written.

If anything fails, or a commit's tree is not the expected one because a hook changed it, HEAD and the index return to their original state. Undo is a soft reset to the old HEAD, redo a mixed reset to the new one, both guarded by HEAD. Unassigned units stay in the working tree, unstaged. Splitting is refused during a merge, rebase, cherry-pick or revert, with conflicts, or with no commit yet.

### Risk rules
Rules are data: path globs, a trigger (any change, file deleted, added line, removed line, large hunk, outside the expected area), severity and explanation. They are evaluated off the main actor. Rules are stored on this Mac; expected area and review marks are stored under the worktree's Git directory.

### AI
AI requests go through `AIProviderController` and its access checks. Only the diff text of units is sent, limited to the provider's budget. Units matching built-in secret patterns are replaced with a note, even if the user disabled the secret rule. Group suggestions refer to numbered units; unknown or repeated numbers are dropped and missing ones stay unassigned. Without a provider, rule-based grouping (formatting, tests, configuration, documentation, folder) is still available.

### Access
`reviewMode` is Pro, like the Worktree Dashboard. Gating Pro first keeps the choice open: it can be loosened later without taking anything from users. The entry points show the existing upgrade sheet.

### Windows
One window per worktree, keyed by path. Menu commands use `WindowScopedNotification` and reach only the key repository window. The Review window closes with its opener because it uses that window's undo manager.

## Risks

- A rule-based flag can be wrong → wording says what was matched, never that code is unsafe.
- Very large diffs → the diff is bounded, files are rendered one at a time, and truncation is shown.
- Hooks that rewrite files (formatters) make a split fail → rollback, and an option to skip hooks.
