# Design

## Context

See proposal.md for motivation and specs/working-tree-checkpoints/spec.md for required behavior.

Current state relevant to this design:

- File-content undo copies individual files into `<gitdir>/macgit/undo/<uuid>/` (`GitFileUndoSnapshotStore`), tracked by `GitUndoSnapshotRegistry`. It snapshots only the paths of one app action and is not suited to whole-tree captures.
- Undo is data-driven: `GitUndoOperation` values executed by `GitUndoExecutor`, stacks in `GitUndoManager`.
- Open repository windows do not watch the working tree. They refresh on app activation and after app mutations through `SyncState`. The only FSEvents code is `RepositoryRootWatcher`, which watches scan roots for repositories appearing or disappearing.
- All Git work goes through `GitStatusService` (`runGit`, `runGitBounded`, `runGitRaw`). Mutating commands are recorded in the session action audit when `RepositoryActionAudit.isAuditable(arguments:)` is true.
- Repository windows have per-window state (`RepositoryWindowContext`, `RepositoryWindowLifecycleController`) and window-scoped command routing (`RepositoryWindowCommandState`, `WindowScopedNotification`).

## Goals / Non-Goals

**Goals:**
- Captures cheap enough to run every time external changes settle, including in large repositories.
- Captures with no visible side effects on Git state, using only Git plumbing.
- Restore that reuses the existing undo and refresh flows.

**Non-Goals:**
- Detecting destructive Git commands run outside the app (for example by watching the reflog). Automatic checkpoints still cover their effect on the working tree when the window is open.
- Agent-session labels (planned with the agent integration issue), worktree dashboard integration, cloud sync of checkpoints or settings.
- Watching repositories that have no open window, or while the app is not running.
- Capturing ignored files, submodule working trees (a submodule is captured as its gitlink only), or Git LFS content beyond what `git add` already does through the LFS clean filter.

## Decisions

### D1. Store checkpoints as Git commits, not file copies
A checkpoint is a commit object built with plumbing:

1. Resolve the worktree's index path with `git rev-parse --git-path index`. Copy the real index to a temporary file in the scratch area of the Git directory. Copying keeps Git's stat cache, so `git add` only rehashes changed files.
2. Index tree: `git write-tree` against the temporary copy (`GIT_INDEX_FILE`), never the real index: `write-tree` on the real index takes `index.lock` and rewrites the index, which collides with Git commands run by other tools at the same time. Record whether the index has unmerged entries; if so, the index tree is omitted and the checkpoint is marked as not index-restorable.
3. Working tree: with `GIT_INDEX_FILE=<temp>`, run `git add -A -- . <exclude pathspecs for oversized untracked files>`, then `git write-tree`.
4. `git commit-tree <worktree-tree> -p <HEAD if any> -p <index-commit> --no-gpg-sign` with a fixed Commit+ author and committer in the environment, so a missing `user.name`/`user.email` or signing configuration never makes a capture fail. Metadata is written as trailers in the message: `Checkpoint-Trigger`, `Checkpoint-Label`, `Checkpoint-Branch`, `Checkpoint-Head`, `Checkpoint-Skipped`.
5. `git update-ref <checkpoint ref> <commit>`, then delete the temporary index.

Alternatives considered: extending `GitFileUndoSnapshotStore`. Copying whole trees would be slow, would duplicate content, and has no diff tooling. `git stash create` does not include untracked files and does not support the size exclusions.

### D2. Ref namespace: `refs/worktree/commit-plus/checkpoints/<timestamp>-<uuid>`
Refs under `refs/worktree/` are per-worktree in Git. Each linked worktree therefore sees only its own checkpoints, `git worktree remove` cleans them up, and garbage collection still treats them as reachable (all three verified with Git 2.49). They are not branches, tags, or remote-tracking refs, so the app's ref lists and normal pushes ignore them. `core.logAllRefUpdates` does not create reflogs for this namespace, so no reflog grows.

Version check (task 1.1): Per-worktree `refs/worktree/` refs were introduced in Git 2.20.0 (earlier than `git restore` in Git 2.23.0, which the app already requires). `GitRuntimeManifest.current` bundles embedded Git 2.53.0, and macOS 26.2+ system Git is Apple Git 2.54.0 (verified directly with `/usr/bin/git` isolating main and linked worktree refs, in addition to Homebrew Git 2.49.0). No fallback namespace is needed.

### D3. Ownership
- `GitStatusService+Checkpoint.swift` contains all Git operations: capture, list (`for-each-ref` with trailer parsing), transient capture without a ref (used for "compare with working tree" and for deduplication), diff stats, restore, delete, and prune. Plain value models go in `Models/WorkingTreeCheckpoint.swift`.
- Capture plumbing is not recorded in the session action audit. It changes no state the user sees, and it would flood the Audit tab. A restore is recorded, because it runs `git restore` and `git read-tree`, which are already auditable.
- A new `@MainActor` `RepositoryCheckpointController` per repository window owns the watcher, debouncing, settings lookup, timeline state, and failure state. It lives with the other per-window state in `RepositoryWindowContext`, and is started and stopped by the window lifecycle. When two windows show the same worktree, one controller per worktree path is shared through a small registry, so captures are not duplicated.
- `WorkingTreeChangeWatcher` (new, in `Services/`) follows `RepositoryRootWatcher`'s FSEvents setup, with file-level events on the worktree root. It reports changed paths and drops anything under the Git directory.

### D4. Automatic trigger and self-change suppression
- Timing: settle period 5 s of quiet; maximum 60 s between checkpoints during continuous changes; at least 30 s between automatic checkpoints. A baseline is captured when the controller starts.
- Ignored-path filter: when changes settle, the collected paths are checked with `git check-ignore --stdin -z`. If every path is ignored, nothing is captured. This keeps build output (DerivedData, `node_modules`) from triggering captures.
- Self-changes: `GitStatusService` keeps a per-worktree activity marker. It counts commands in flight that can write the working tree (`RepositoryActionAudit.mayWriteWorkingTree`, a subset of the auditable commands that excludes `fetch`, `push`, ref, config and index-only commands, so a long fetch never hides an agent's edits) and stores the time the last one ended. Direct file writes by the app, such as file-snapshot undo restore or the conflict editor's save, mark activity through the same API. Events that arrive while the app is mutating, or within 2 s after, are dropped.
- Deduplication: the capture computes the worktree and index trees first. If both equal those of the latest checkpoint, it stops before `commit-tree`/`update-ref`.
- Imperfect suppression is acceptable. The worst case is one extra checkpoint, which deduplication or pruning then removes.

### D5. Restore algorithm
1. Refuse when `MERGE_HEAD`, `CHERRY_PICK_HEAD`, `REVERT_HEAD`, `BISECT_LOG`, `rebase-merge/`, or `rebase-apply/` exists in the Git directory. Reuse the existing in-progress-operation detection in `GitStatusService` where it covers these.
2. Capture a `before-restore` checkpoint B, without deduplication.
3. Find the paths in scope with `git diff --name-only -z --no-renames B <target>`, limited to the selected paths for a partial restore. Paths present in the target are written with `git restore --source=<target> --worktree -- <paths>`, which leaves the index alone. Paths absent from the target are deleted from the working tree, and directories left empty are removed.
4. For a full restore, when `HEAD` equals the checkpoint's `Checkpoint-Head` and the checkpoint has an index tree, also restore the index with `git read-tree <index-tree>`. Otherwise leave the index and tell the user beforehand, as the spec requires.
5. Register `GitUndoOperation.restoreCheckpoint(target:, scope:, restoreIndex:)`. Undo restores from B with the same scope; redo restores from the target. Undo and redo go through the same service function, which captures its own before-restore checkpoint. Undo and redo carry the worktree tree they expect to find in scope (the restored target for undo, the before-restore state for redo) and are refused, without leaving a checkpoint behind, if later edits changed those files. Restore paths are passed with `GIT_LITERAL_PATHSPECS=1`, and the index is only rewritten when it differs from the target's. Checkpoints referenced by the undo stack are protected from pruning, following the `GitUndoSnapshotRegistry` pattern.
6. Refresh with `SyncState.refresh(repositoryURL:force:)` and post the existing repository change notifications.

### D6. Comparing
- Checkpoint against the previous checkpoint: the existing commit/reference comparison path, diffing two trees with the existing diff views (`DiffView` / `ReferenceDiffView`).
- Checkpoint against the working tree: take a transient capture (D1 without `update-ref`) and diff the two trees. Untracked files are then included, which plain `git diff <commit>` would miss.
- Diff stats in the timeline come from `git diff --shortstat` between consecutive checkpoint trees. They are computed lazily for visible rows and cached by checkpoint id.

### D7. UI and commands
- Repository menu: "Create Checkpoint…" (`⇧⌘K`, verified non-conflicting across all app menus) and "Show Checkpoints". Both are routed through `RepositoryWindowCommandState` / `WindowScopedNotification.post` with the key window as `object`. The controller filters on its own window.
- The Checkpoints view is a per-repository auxiliary window, like the existing comparison windows. It has the timeline list on the left and the file list and diff on the right, with actions to restore all, restore selected files, compare against the working tree or the previous checkpoint, and delete. Restore and delete use confirmation dialogs.
- Create Checkpoint opens a small sheet with an optional label field.
- Git undo menu commands only reach the key repository window, and the Checkpoints window has no repository scene, so its restore banner offers an Undo button that runs the repository window's undo flow. The controller also refreshes the timeline on `.repositoryDidChange` for its repository.
- A footer in the timeline shows the last automatic checkpoint time, or the last failure (spec: failures are non-blocking).

### D8. Settings and plan
- Global: `@AppStorage("checkpoints.automaticEnabled")`, default true, in `AdvancedSettingsView`. It stays local and is not added to `CloudSettingsDocument`, so there is no Firebase contract change.
- Per repository: the local Git config key `commitplus.checkpoints.automatic` (`true`/`false`; unset means follow the global setting), edited in `RepositorySettingsSheetView`. It stays with the repository on this Mac and is never pushed.
- Size limit for untracked files: 50 MB per file (constant for now).
- Retention: automatic and before-restore checkpoints are kept for up to 7 days and up to 100 per worktree. Manual checkpoints are never pruned automatically. Pruning runs after each capture and when a controller starts, and only deletes refs; Git's normal `gc` reclaims the objects.
- Not plan-gated. No entry in `FeatureAccessMatrix`, so there is no fallback behavior to define.

## Risks / Trade-offs

- [Large repositories make `git add -A` slow] → Seed the temporary index from the real index (stat cache), run captures off the main actor at utility priority, never run two captures for one worktree at once, and skip a capture while the previous one is still running.
- [Disk growth from many automatic checkpoints of large files] → Untracked-file size limit, deduplication, retention limits, and Git object deduplication between checkpoints. Objects stay until Git's `gc` runs; this is documented in the settings help text.
- [Capturing while an agent is half-way through writing a file] → The settle period reduces this. A torn state is still a valid checkpoint, and the next one captures the finished state.
- [`index.lock` contention with an agent running git] → Capture never locks the real index (it reads it and writes only a temporary index). Restore can hit a lock: it fails with a clear message and nothing is partly applied, because the before-restore checkpoint already exists.
- [User runs `git push --mirror` outside the app] → Verified with Git 2.49: a mirror push does send the main worktree's `refs/worktree/…` refs (linked worktrees' refs are not sent). Ordinary branch pushes never include them, and the app itself never pushes them or mirror-pushes. Document this in the settings help text; users who mirror-push can turn automatic checkpoints off for that repository.
- [Restore deletes files created after the checkpoint] → Confirmation lists the files to be deleted, and the before-restore checkpoint plus undo make it reversible.
- [Clean/smudge filters (LFS) run during capture] → Accepted. This matches what `git add` does, and LFS objects go into the local LFS store. Captures use the same resolved Git and LFS runtime as other commands.

## Migration Plan

Additive feature, no data migration. Rollback is to ship without the controller. Leftover refs under the checkpoint namespace are harmless and can be removed with `git for-each-ref --format='delete %(refname)' refs/worktree/commit-plus | git update-ref --stdin`.

## Performance Notes (Task 5.4)

- Synthetic 20,000-file repository benchmark (200 directories × 100 tracked files, 1 modified tracked file + 1 new untracked file, Apple Git 2.54.0, full D1 capture sequence including temp-index seeding, `write-tree`, `ls-files --others`, `git add -A`, `commit-tree` ×2, `update-ref`, and temp-index cleanup): Run 1: `212.5 ms`, Run 2: `204.3 ms`, Run 3: `203.4 ms` (**median `204.3 ms`**).
- Interactive UI responsiveness during automatic capture in the running app still requires manual verification alongside task 5.3.

## Open Questions

- Keyboard shortcut for Create Checkpoint: resolved as `⇧⌘K` (verified non-conflicting with existing menu shortcuts).
- Whether retention limits should become user-editable settings. They can be added later without changing this design.
