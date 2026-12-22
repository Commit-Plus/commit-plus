# Questions and deviations

1. **Header button.** The sidebar Worktrees header has one accessory slot (the "+" menu) and a context menu. The dashboard entry is a "Worktree Dashboard..." item in both, not a separate header button. A second button would need a new header accessory in the native sidebar rows. Confirm this is acceptable.
2. **Edit > Undo while the dashboard is key.** The dashboard is a plain `NSWindow` (like Checkpoints), so the app's `FocusedValues`-driven Edit menu may be disabled while it is key. The dashboard has its own Undo and Redo buttons that call the opener window's undo flow; Edit > Undo works in the opener window. Needs the manual check in 6.2.
3. **Rebase preconditions.** design.md lists "base checked out and target clean" as shared by all actions. Rebase runs in the source worktree and does not touch the base, so it only requires a clean source worktree (matches the spec). The target is not required for rebase.
4. **Plan check before land actions (3.1).** The plan check lives in `WorktreeDashboardController` (`isPlanAllowed`, tested in `WorktreeDashboardControllerTests`), not in `GitStatusService`, because the plan comes from the account state. The repository-state refusals are tested in `WorktreeDashboardLandIntegrationTests`.
5. **Redo.** Redo of every land action resets HEAD to the recorded new commit (guarded by clean tree and expected HEAD) instead of re-running Git, so redo reproduces exactly what the action produced. Merge/squash/cherry-pick undo also requires a clean working tree.
6. **Discard safety ref.** The ref always points at a temporary commit (even for a clean worktree) so its commit date is the discard date and 14-day pruning works. Undo deletes the ref; redo recreates it.
7. **Untracked paths** use `ls-files --others --exclude-standard` rather than `status --porcelain=v2 -z` (same result, simpler).
8. **Tasks 4.2-4.4** are verified by build only; the manual check is task 6.2 (left unticked).
