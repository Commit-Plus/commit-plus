# Design

## Context

See proposal.md (Why) and specs/worktree-dashboard/spec.md for the required behavior. Relevant current state:

- **Worktrees.** `GitStatusService+Worktree.swift` lists worktrees through `worktree list --porcelain`, with dirty counts and labels from `WorktreeLabelStore`. Add, remove, lock and move actions live in the sidebar (`SidebarView+WorktreeActions.swift`). A worktree branch's base is not stored anywhere.
- **Conflict prediction.** `GitStatusService+CurrentBranchIntegration.swift` already predicts conflicts with `git merge-tree --write-tree --name-only` and parses the output (`mergeTreeConflictPaths`).
- **Land operations.** These already exist: `merge(branch:options:)`, `squashCommits`, `cherryPickCommits`, `rebaseCommit`, `deleteBranch` and `removeWorktree`.
- **Undo.** `GitUndoEntry` carries its own `repositoryURL`, so an entry can target any worktree. Operations already include:
  - `resetHead(expectedHead:)`
  - `requireHead`, `requireLocalBranchTip`, `requireCleanWorkingTree`
  - `createLocalBranch`, `deleteLocalBranch`
  - `removeGitFlowWorktree` / `recreateGitFlowWorktree`
- **Checkpoints.** Checkpoint refs live under `refs/worktree/commit-plus/checkpoints/`. These refs are private to each worktree and disappear when the worktree is removed.
- **Agent data.**
  - Agent sessions appear as `agent`-trigger checkpoints with a `sessionLabel` in the worktree they ran in.
  - Agent actions appear as audit records with origin agent and `actorName`, keyed by worktree path.
  - The app keeps no live registry of MCP sessions; each MCP server is a separate process.
- **Existing patterns to reuse.**
  - `CheckpointsWindowController`: a per-repository `NSWindowController` that hosts SwiftUI and is opened from `MainWindowView`.
  - `WorkingTreeChangeWatcher`: FSEvents per worktree root, already filtering `.git` noise.

## Goals / Non-Goals

**Goals**
- One dashboard per repository that stays responsive with about 10 worktrees, each changing continuously.
- No new Git process code: all Git work goes through `GitStatusService`.

**Non-Goals**
- **Live agent presence:** no new IPC from MCP servers to the app. "Agent" means the last recorded session.
- **Spawning agents** or creating a worktree for an agent from the dashboard (issue "Later").
- **Notifications.**
- **Editing or resolving conflicts in the dashboard:** conflicts are handed to the existing repository window.
- **Remote or pull request actions** (push, open PR).

## Decisions

### 1. Ownership

- **`GitStatusService+WorktreeDashboard.swift` (new).** Holds the data reads (per-worktree stats, changed paths, combined diff, base detection, conflict preview) and the land operations that need more than one existing call (squash-land, discard with a safety snapshot).
- **`WorktreeDashboardController` (`@MainActor`, `ObservableObject`, new).** Coordinates the dashboard:
  - rows, selection and refresh coalescing
  - file watchers per worktree
  - confirmations, undo registration and posting repository notifications
- **Views.** They only present the data and call the controller's callbacks.

This follows `RepositoryCheckpointController` + `GitStatusService+Checkpoint`; no parallel Git layer.

### 2. Window and scoping

- **Window controller.** `WorktreeDashboardWindowController`, modeled on `CheckpointsWindowController`.
- **One window per repository.** A process-wide registry keyed by the Git common directory (`gitCommonDirectory(in:)`) ensures every worktree window of one repository reaches the same dashboard; opening again brings it forward.
- **Entry points.**
  - a button in the sidebar Worktrees header (`WorktreeHeaderAction`)
  - **Repository → Worktree Dashboard** (no shortcut: ⌥⌘W reads as "Close All" on macOS), routed through `FocusedValues` like the other repository commands so that only the key window's repository is affected
- **Undo manager.** The dashboard uses the `GitUndoManager` of the window that opened it, as the Checkpoints window does. Edit → Undo works while the dashboard is key, and each entry's `repositoryURL` names the worktree it changes. When that window closes, the dashboard closes too.

### 3. Plan gating

Add `PlanFeature.worktreeDashboard` with `FeaturePlans(free: .no, pro: .yes)`. Check it through `FeatureAccessResolver` in two places:

- when opening (deny → existing `ProUpgradeSheet`)
- again before each land action (a plan change while the window is open)

No Firebase change: the matrix is the only source of plan access. The `featurePolicies/release` document for older apps does not need the key.

### 4. Base branch

Resolution order:

1. **User override,** stored locally per repository and branch in a small store next to `WorktreeLabelStore`. It is not synced and is not added to `CloudSettingsDocument`.
2. **Creation source.** The first reflog entry of the branch (`git reflog show --format=%gs <branch>`, last line), when it reads `branch: Created from <ref>` and `<ref>` resolves to a local branch, or to a remote branch mapped to its local branch.
3. **Repository default branch:** `origin/HEAD`'s branch if a local branch of that name exists, else the main worktree's branch.

Alternatives considered:

- *Always the default branch.* Wrong for stacked agent branches.
- *Asking at creation.* Does not cover worktrees made by agents or the terminal.

### 5. Stats and changed paths

For each worktree, with `mb = merge-base(base, HEAD)`:

| Value | Source |
|---|---|
| ahead / behind | `rev-list --left-right --count base...HEAD` |
| added / removed lines | `diff --numstat mb` run in the worktree (covers committed and uncommitted tracked changes), plus untracked text files counted as added |
| changed paths | `diff --name-only mb` + untracked paths from `status --porcelain=v2 -z` |
| last modified | newest mtime among changed paths (capped at 500 stat calls), else the HEAD commit time |

- **Concurrency.** Worktrees are read concurrently with a task group, as `worktrees(in:)` does today.
- **Overlap detection.** The controller intersects the changed-path sets; this needs no extra Git calls.

### 6. Activity and refresh

- **Watchers.** One `WorkingTreeChangeWatcher` per worktree root.
- **Active indicator.** An event marks the worktree active for 30 s (a timer clears it).
- **Coalescing.** Events schedule a refresh of that worktree only, at most one Git refresh per worktree every 3 s.
- **Full reload.** Repository notifications (`.repositoryDidChange`, `.repositoryLocalStateDidRefresh`) trigger a full reload: the worktree list can change.
- **Concurrency rules.** All Git work runs off the main actor; results apply on the main actor with a generation counter, as `SyncState` does, so stale results are dropped.

### 7. Agent column

Per worktree, take the newer of:

- the newest `agent` checkpoint in that worktree (its `sessionLabel` and capture time), read through the existing checkpoint listing
- the newest audit record with origin agent for that worktree path (its `actorName` and `finishedAt`)

Display the agent name and a relative time.

Rejected: a heartbeat file written by the MCP server. It would add a new cross-process contract for a small gain, and can come later with notifications.

### 8. Combined diff

`git diff mb` in the worktree, plus untracked files shown as added. It reuses the existing diff parsing and read-only diff views used by the Checkpoints window comparison.

### 9. Conflict preview

- **Inputs.** For each side, use HEAD when the worktree is clean. Otherwise build a temporary commit of its working tree with the technique checkpoints use (temporary index, `write-tree`, `commit-tree` with HEAD as parent), without creating a ref.
- **Command.** `git merge-tree --write-tree --name-only --no-messages -z <left> <right>`, parsed with `mergeTreeConflictPaths`.
- **Side effects.** Unreferenced objects are left for `git gc`. No index, ref or working tree changes.
- **Older Git.** If Git rejects `--write-tree` (older than 2.38), report "Conflict preview needs Git 2.38 or later".

### 10. Land actions and undo

Shared preconditions, checked just before running and shown in the confirmation:

- the action is allowed by the plan
- the base is checked out in some worktree (the "target")
- the target is clean and no operation is in progress there
- for merge and squash, the source is clean
- for rebase, the source is clean

A failure produces a refusal message; nothing runs. Each action runs through the existing `GitStatusService` call, so it appears in the audit log as a user action. Undo is registered only after success:

| Action | Runs in | Git | Undo (in the same worktree) |
|---|---|---|---|
| Merge | target | `merge(branch:options:)` (no-ff off, default message) | `sequence([requireHead(new), resetHead(old, .hard, expectedHead: new)])` |
| Rebase | source | `rebase <base>` | `sequence([requireCleanWorkingTree, resetHead(oldTip, .hard, expectedHead: newTip)])` |
| Squash | target | `merge --squash <branch>` then `commit -m <message>` | same as merge |
| Cherry-pick | target | `cherryPickCommits(selected, oldest first)` | same as merge |
| Discard | main worktree | snapshot, `worktree remove --force`, `branch -D` | restore (below) |

- **Squash message.** Prefilled with the branch's commit subjects. Generating a message with the existing commit-message providers is optional, with the same plan rules as today.
- **Discard snapshot.**
  1. When the worktree has uncommitted changes, create a snapshot commit of its working tree (as in §9).
  2. Store the branch tip and the snapshot under a shared ref `refs/commit-plus/discarded-worktrees/<uuid>`, since `refs/worktree/*` refs vanish with the worktree. The ref keeps the objects safe from `gc`.
  3. Undo is `restoreDiscardedWorktree(path:branch:tip:snapshot:label:ref:)`, a new `GitUndoOperation` case. It:
     - requires the branch to be absent and the path to be free
     - recreates the branch at `tip` and the worktree at `path` (as `recreateGitFlowWorktree` does)
     - restores the snapshot into the working tree
     - restores the label
     - deletes the ref
  4. Redo removes it again.
  5. Refs older than 14 days are pruned when the dashboard opens.
- **Conflicts.** When merge, rebase, squash or cherry-pick stops on conflicts, the controller registers no undo, posts `.repositoryDidChange`, and opens or brings forward the target worktree's repository window. That window uses the existing open-repository path, the one used for agents (`openRepositoryInBackgroundForAgent`, but brought to the front).
- **Refresh.** After success or undo, post `WindowScopedNotification`/`.repositoryDidChange` for every affected worktree URL. Windows refresh through `SyncState` as usual.

## Risks / Trade-offs

- [Many worktrees, many Git processes] → Per-worktree coalescing (3 s), concurrent reads capped at 4, full reloads only on repository notifications.
- [Reflog-based base detection is missing or wrong (reflog expired, branch made by `checkout -b` elsewhere)] → Default-branch fallback and a visible, editable base per row.
- [Discard snapshot does not keep ignored files] → The confirmation says ignored files are not kept, matching checkpoints.
- [Rebase undo with `reset --hard` loses changes made after the rebase] → The precondition requires a clean working tree and an unchanged HEAD.
- [Undo tied to the opener window] → The dashboard closes with that window, so it never registers on a closed window's undo stack.
- [The agent column shows the last session, not live presence] → The relative time makes this clear; live presence is a non-goal.

## Migration Plan

- No data migration. The new local store for base overrides starts empty.
- Rollout is an app release.
- Rollback: remove the feature key from the matrix and hide the entry points. Leftover `refs/commit-plus/discarded-worktrees/*` refs are harmless and pruned after 14 days by newer builds.
