# Tasks

## 1. Plan gating

- [x] 1.1 Add `PlanFeature.worktreeDashboard` (Free: no, Pro: yes) to `FeatureAccessMatrix.swift`. Verify the existing feature-access tests pass with a case asserting Free is denied and Pro allowed.

## 2. Dashboard data (`GitStatusService+WorktreeDashboard.swift`)

- [x] 2.1 Base branch resolution:
  - reflog "Created from", then default branch
  - a local, unsynced override store next to `WorktreeLabelStore`

  Verify with `WorktreeDashboardIntegrationTests`, covering created-from-main, a stacked branch, an expired reflog fallback, and an override that persists across store instances.
- [x] 2.2 Per-worktree stats:
  - ahead/behind and numstat against the merge-base including uncommitted and untracked
  - changed paths and last modified
  - missing, locked, detached and prunable states

  Verify with integration tests on temporary repositories with several worktrees, including a deleted worktree folder.
- [x] 2.3 Overlap detection (pure function over changed-path sets). Verify with unit tests for 2 and 3 worktrees sharing files.
- [x] 2.4 Conflict preview with temporary commits for dirty worktrees and no ref, index or working tree changes. Verify with integration tests:
  - conflicting and non-conflicting pairs, including uncommitted edits
  - asserting `git status`, refs and the index are unchanged afterwards
  - mapping an unsupported-Git error to "unavailable"
- [x] 2.5 Combined diff against the base (committed, uncommitted and untracked). Verify with an integration test.
- [x] 2.6 Agent column: newest agent checkpoint `sessionLabel` or agent audit record per worktree. Verify with tests using a checkpoint with the `agent` trigger and an agent audit record.

## 3. Land actions and undo

- [x] 3.1 Preconditions (plan, base checked out somewhere, target clean, no operation in progress, source clean where required) returning refusal messages. Verify with integration tests for each refusal.
- [x] 3.2 Merge, rebase, squash-land and cherry-pick in the right worktree, each with its undo entry built only after success. Verify with `WorktreeDashboardLandIntegrationTests`:
  - each action followed by undo and redo
  - undo refused after the branch moved
- [x] 3.3 Discard:
  - safety snapshot under `refs/commit-plus/discarded-worktrees/<uuid>`
  - worktree removal and branch deletion
  - new `GitUndoOperation.restoreDiscardedWorktree` in `GitUndoModels`/`GitUndoExecutor`
  - pruning after 14 days

  Verify with integration tests:
  - discarding a dirty worktree and undoing restores folder, branch, uncommitted files and label
  - main and locked worktrees are refused
  - pruning
- [x] 3.4 Conflict handover: stopped merge, rebase or cherry-pick registers no undo and reports the target worktree. Verify with an integration test that produces a conflict.

## 4. Controller, window and entry points

- [x] 4.1 `WorktreeDashboardController`:
  - rows, selection and a generation counter
  - per-worktree `WorkingTreeChangeWatcher` with a 30 s active window and 3 s coalescing
  - full reload on repository notifications
  - posting `.repositoryDidChange` for affected worktrees after actions

  Verify with controller unit tests using a fake clock or short intervals.
- [x] 4.2 `WorktreeDashboardWindowController`:
  - registry keyed by Git common directory
  - bring-to-front on reopen
  - closes with its opener window

  Verify by build and the manual check in 6.2.
- [x] 4.3 Views:
  - worktree list with the columns from the spec, active and overlap indicators, and an editable base
  - diff pane
  - conflict preview sheet
  - confirmations (discard counts, editable squash message, commit picker for cherry-pick)

  Keep views presentation-only. Verify by build and the manual check in 6.2.
- [x] 4.4 Entry points:
  - Worktrees header button
  - Repository → Worktree Dashboard through `FocusedValues`, acting on the key window only
  - Pro gating with `ProUpgradeSheet` on open and before land actions
  - conflict handover bringing the target worktree's window forward

  Verify by build and the manual check in 6.2.

## 5. Documentation

- [x] 5.1 Add `../docs-page/features/worktree-dashboard.mdx` (opening it, columns, base branch, overlap and conflict preview, land actions and undo, Pro). Add it to `docs.json` and `mint.json`, and verify with `npx mint validate` and `npx mint broken-links`.
- [x] 5.2 Update the pricing page in `../landing-page` to list the Worktree Dashboard under Pro, and verify the diff. This needs no Firebase deployment.

## 6. Validation

- [x] 6.1 Run `xcodebuild -project macgit.xcodeproj -scheme macgit -destination 'platform=macOS' -only-testing:macgitTests/WorktreeDashboardIntegrationTests -only-testing:macgitTests/WorktreeDashboardLandIntegrationTests -only-testing:macgitTests/WorktreeDashboardControllerTests -only-testing:macgitTests/FeatureAccessPolicyTests test`, then `openspec validate add-worktree-dashboard --strict` and `git diff --check`.
- [x] 6.2 Manual UI review in the Debug app with a repository of 3 worktrees and two agents running:
  - layout at the smallest and a large window size
  - active indicator and agent column
  - overlap flag and conflict preview
  - each land action with undo from Edit → Undo
  - conflict handover
  - Free-plan upgrade prompt
  - menu command with two repositories open

## Workflow follow-up

- Archive the change after implementation and the manual review are done, then close issue #95 once released.
