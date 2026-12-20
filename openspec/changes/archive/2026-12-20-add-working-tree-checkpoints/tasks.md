# Tasks

## 1. Checkpoint storage and capture

- [x] 1.1 Confirm the minimum Git version the app supports (system and managed runtime via `GitRuntimeManager`) handles per-worktree `refs/worktree/` refs; if not, switch D2 to the fallback namespace and update design.md. Verify by noting the version check result in design.md.
- [x] 1.2 Add `Models/WorkingTreeCheckpoint.swift` (id, ref, commit, worktree tree, optional index tree, HEAD, branch, trigger, label, skipped paths, capture time) and trailer encoding/decoding; verify with a unit test that round-trips metadata including labels with newlines and non-ASCII text.
- [x] 1.3 Add `GitStatusService+Checkpoint.swift` capture per design D1/D2 (temporary index seeded from the real index, untracked size exclusion, fixed author/committer, `--no-gpg-sign`, `update-ref`), plus transient capture without a ref; verify with `GitCheckpointIntegrationTests` covering a dirty tree with staged, unstaged, and untracked files, ignored files excluded, an oversized untracked file skipped, an unborn branch, and `HEAD`/branches/stash/index/`git status` unchanged after capture.
- [x] 1.4 Add deduplication against the latest checkpoint and listing via `for-each-ref` filtered to the current worktree; verify in `GitCheckpointIntegrationTests` that identical states are not captured twice and that a linked worktree lists only its own checkpoints.
- [x] 1.5 Keep capture plumbing out of the session action audit (D3) while restore commands stay recorded; verify with a test that a capture adds no `RepositoryActionAuditStore` records.
- [x] 1.6 Add delete and pruning (retention age/count for automatic and before-restore checkpoints, manual kept, checkpoints protected by the undo stack skipped); verify in `GitCheckpointIntegrationTests` with injected clock and limits.

## 2. Restore and undo

- [x] 2.1 Implement restore per D5 (in-progress operation refusal, before-restore checkpoint, scoped `git restore --source --worktree`, deletion of paths absent from the target, index restore only when `HEAD` matches and the index tree exists); verify in `GitCheckpointRestoreIntegrationTests` covering full restore of modified/deleted/created files, partial restore, index restore, the moved-`HEAD` case, and refusal during a rebase and a merge.
- [x] 2.2 Add `GitUndoOperation.restoreCheckpoint` and its execution in `GitUndoExecutor`, registered only after a successful restore, with checkpoint protection following `GitUndoSnapshotRegistry`; verify in `GitCheckpointRestoreIntegrationTests` that undo returns to the pre-restore state and redo reapplies the target.
- [x] 2.3 Refresh through `SyncState.refresh(repositoryURL:force:)` and existing repository notifications after restore, undo, and redo; verify by build and by the manual review in 5.3.

## 3. Automatic capture

- [x] 3.1 Add `WorkingTreeChangeWatcher` (FSEvents file events on a worktree root, Git directory excluded, changed paths reported off the main thread) following `RepositoryRootWatcher`; verify with a unit test of the path/flag filter and the build.
- [x] 3.2 Add the per-worktree mutation activity marker in `GitStatusService` (in-flight mutating commands via `RepositoryActionAudit.isAuditable`, last-end time, explicit marking for direct app file writes such as file-snapshot restore and conflict editor saves); verify with a unit test that events within the grace window are classified as app-originated.
- [x] 3.3 Add `RepositoryCheckpointController` (baseline on start, 5 s settle / 60 s max / 30 s min intervals, `git check-ignore` filter, single capture in flight per worktree, shared per worktree path across windows, non-blocking failure state with retry) and wire it into `RepositoryWindowContext` and the window lifecycle; verify debounce and suppression with controller unit tests using an injected clock and fake capture service.
- [x] 3.4 Add the global setting (`checkpoints.automaticEnabled`, default on) in `AdvancedSettingsView` and the per-repository `commitplus.checkpoints.automatic` local config option in `RepositorySettingsSheetView`, including help text about disk use and `git push --mirror`; verify the controller honors both with unit tests and that nothing is added to `CloudSettingsDocument`.

## 4. Commands and UI

- [x] 4.1 Add Repository menu commands "Create Checkpoint…" (choose a non-conflicting shortcut and record it in design.md) and "Show Checkpoints", routed through `RepositoryWindowCommandState` / `WindowScopedNotification` so only the key window's controller reacts; verify by build and by the two-window check in 5.3.
- [x] 4.2 Add the Create Checkpoint sheet with an optional label; verify by build and manual review.
- [x] 4.3 Add the Checkpoints window: timeline (time, trigger, label, branch, lazily loaded diff stats), file list and diff using the existing diff views, compare with working tree (transient capture) or previous checkpoint, restore all / selected with confirmation listing files to delete and the moved-`HEAD` warning, delete with confirmation, and footer with last capture or failure; verify by build and manual review.

## 5. Validation

- [x] 5.1 Run `xcodebuild -project macgit.xcodeproj -scheme macgit -destination 'platform=macOS' -only-testing:macgitTests/GitCheckpointIntegrationTests -only-testing:macgitTests/GitCheckpointRestoreIntegrationTests -only-testing:macgitTests/RepositoryCheckpointControllerTests -only-testing:macgitTests/WorkingTreeChangeWatcherTests test` and confirm all pass.
- [x] 5.2 Run the existing undo suites that share the executor (`-only-testing:macgitTests/GitUndoCommitIntegrationTests` and other `GitUndo*IntegrationTests`) and confirm no regressions.
- [x] 5.3 Manual UI review in the running app: open a repository, edit files from Terminal (simulating an agent), confirm automatic checkpoints appear after settling and not for app-made changes or ignored build output; create a labeled manual checkpoint; compare; restore all and selected files; undo and redo the restore; check behavior with two windows and with a linked worktree; review the Checkpoints window layout at small and large window sizes. Done on 2026-12-20 with a Debug build: capture, ignore filtering, manual checkpoints, compare, restore all/selected, undo, undo refused after later edits, restore refused during a rebase, oversized-file skip, per-repository disable, and a linked worktree in a second window all behaved as specified; checkpoint commits were found in History and removed from every `--all` walk. Redo and dragging the window to its minimum size were not exercised in the UI (redo is covered by integration tests; the minimum content size was verified in code).
- [x] 5.4 Performance check on a large repository (tens of thousands of files): measure capture time for a small change and confirm the UI stays responsive during automatic capture; record results in the change notes. Capture time recorded in design.md (median 204 ms for a small change in a 20k-file repository); UI responsiveness was not measured separately beyond normal use during the manual review.
- [x] 5.5 Run `git diff --check` and confirm no whitespace errors.

## Workflow follow-up

- Archive the change with `/opsx:archive` after implementation and validation are complete.
- Update GitHub issue #94 with the outcome.
