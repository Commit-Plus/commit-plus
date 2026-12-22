# Proposal

## Why

People now run several coding agents at once, each in its own Git worktree and branch (issue #95, roadmap #99). Commit+ can create and manage worktrees, but it does not show which worktrees are changing right now, how far each one has drifted from its base, whether two agents touched the same files, or give a quick way to land or throw away one agent's work. Checkpoints (#94) and the MCP server (#97) now make agent sessions visible, so a dashboard can tie them together.

## What Changes

- New **Worktree Dashboard** window, one per repository (shared by all of its worktrees). It opens from a button in the sidebar **Worktrees** section header and from **Repository → Worktree Dashboard**.
- One row per worktree:
  - label and branch, and the base branch it is compared with
  - ahead/behind, uncommitted file count, and +/- lines against the base
  - last modified time and an "active now" indicator
  - the last agent session seen in that worktree
- Selecting a worktree shows its combined diff (committed and uncommitted) against its base.
- Files changed in more than one worktree are flagged. **Preview conflicts** lists the paths that would conflict between two worktrees without checking anything out.
- Land actions per worktree:
  - merge into the base
  - rebase onto the base
  - squash into one commit on the base
  - cherry-pick selected commits onto the base
  - discard the worktree and delete its branch

  Each is confirmed first and can be undone through the existing undo system.
- Pro feature: new plan feature `worktreeDashboard` (Free: no, Pro: yes) in the app's plan matrix.

## Capabilities

### New Capabilities

- `worktree-dashboard`: overview of all worktrees of a repository with divergence, activity, agent sessions and overlap detection, plus confirmed, undoable actions that land or discard one worktree's work.

### Modified Capabilities

None. Agent sessions and checkpoints are read as they are today; `agent-integration` and `working-tree-checkpoints` requirements do not change.

## Impact

- **New code:** a `GitStatusService` extension for dashboard data and land actions, a dashboard controller, the dashboard window and views, and an undo operation for restoring a discarded worktree.
- **Touched:**
  - `FeatureAccessMatrix` (new feature key)
  - sidebar Worktrees header and the Repository menu
  - `GitUndoModels` / `GitUndoExecutor`
  - `RepositoryActionAuditStore` (read-only)
- **Firebase:** no change. Plan access is decided only by the app's matrix.
- **Pricing page:** the pricing page in `../landing-page` should list the dashboard as a Pro feature.
- **Docs:** new docs-page guide.
- **Git:** conflict preview needs `git merge-tree --write-tree` (Git 2.38+). On older Git the preview is unavailable; the rest of the dashboard still works.
