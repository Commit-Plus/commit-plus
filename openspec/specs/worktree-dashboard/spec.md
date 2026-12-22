# worktree-dashboard Specification

## Purpose

Lets people who run several coding agents in parallel worktrees see what each worktree is doing, spot overlapping changes before they collide, and land or discard one worktree's work safely from one place.

## Requirements

### Requirement: Open the worktree dashboard for a repository
The application SHALL provide a Worktree Dashboard window per repository, opened from the sidebar Worktrees section header and from the Repository menu. All worktrees of one repository SHALL share one dashboard window; opening it again SHALL bring the existing window forward. The menu command SHALL act on the repository of the key window only.

#### Scenario: Open from the sidebar
- **WHEN** a Pro user clicks the dashboard button in the Worktrees section header
- **THEN** the Worktree Dashboard window for that repository opens

#### Scenario: Open again from another worktree window
- **WHEN** the dashboard is open and the user opens it from a window of another worktree of the same repository
- **THEN** the existing dashboard window comes forward and no second window opens

#### Scenario: Menu command with several repositories open
- **WHEN** two repositories are open and the user chooses Repository → Worktree Dashboard
- **THEN** only the dashboard of the key window's repository opens

### Requirement: Gate the dashboard on the Pro plan
The dashboard SHALL be available only when the plan feature `worktreeDashboard` is allowed, which the plan matrix grants to Pro and not to Free. For a Free user, opening it SHALL show the existing upgrade prompt instead of the window. Existing worktree actions in the sidebar SHALL stay available on every plan.

#### Scenario: Free user opens the dashboard
- **WHEN** a Free user clicks the dashboard button or menu item
- **THEN** the upgrade prompt for Pro appears and no dashboard window opens

#### Scenario: Plan changes while the window is open
- **WHEN** a Pro user's plan changes to Free while the dashboard is open
- **THEN** land actions are refused with the upgrade prompt and the window can still be closed

### Requirement: List every worktree with its state
The dashboard SHALL list every worktree of the repository with its label, branch, base branch, ahead and behind counts against the base, uncommitted file count, added and removed lines against the base including uncommitted changes, and last modified time. A detached, locked, missing or prunable worktree SHALL be shown with that state instead of failing the list. The list SHALL be a sidebar of fixed-height entries with short relative times, so refreshes do not change their layout.

#### Scenario: Worktree with commits and uncommitted changes
- **WHEN** a worktree's branch is 3 commits ahead of and 1 behind its base and has 2 modified files
- **THEN** its row shows ahead 3, behind 1, 2 uncommitted files and the combined added and removed line counts

#### Scenario: Missing worktree folder
- **WHEN** a worktree's folder has been deleted outside Commit+
- **THEN** its row is shown as missing and the other rows still load

### Requirement: Choose the base branch of each worktree
The dashboard SHALL compare each worktree with a base branch. By default the base SHALL be the branch the worktree's branch was created from when Git recorded it, otherwise the repository's default branch. The user SHALL be able to change the base of a worktree, and that choice SHALL be kept on this Mac only.

#### Scenario: Branch created from main
- **WHEN** a worktree's branch was created from `main`
- **THEN** its base is `main`

#### Scenario: User changes the base
- **WHEN** the user sets a worktree's base to `develop`
- **THEN** its counts and diff are computed against `develop`, and the choice is still applied after Commit+ restarts

### Requirement: Show worktree activity
The dashboard SHALL mark a worktree as active while files in it changed within the last 30 seconds. It SHALL update counts and activity without blocking the interface. Repeated file changes SHALL be coalesced so that a busy worktree does not trigger a Git refresh more than once every few seconds.

#### Scenario: Agent is editing files
- **WHEN** files in a worktree change
- **THEN** its row shows the active indicator and updated counts within a few seconds

#### Scenario: Agent stops
- **WHEN** no file in the worktree changes for 30 seconds
- **THEN** the active indicator is removed and the last modified time remains

### Requirement: Show the agent session of each worktree
For each worktree, the dashboard SHALL show the most recent agent session that Commit+ recorded there, through an agent checkpoint or an agent action in the audit log, with the agent name and how long ago it was last seen. A worktree with no recorded agent session SHALL show none.

#### Scenario: Claude Code working in a worktree
- **WHEN** a Claude Code MCP session started in a worktree 5 minutes ago
- **THEN** that worktree's row shows Claude Code, last seen about 5 minutes ago

#### Scenario: No agent session
- **WHEN** no agent checkpoint or agent action exists for a worktree
- **THEN** its row shows no agent

### Requirement: Show the combined diff of a worktree
Selecting a worktree SHALL show its changes against its base, combining committed and uncommitted changes including untracked files, with the list of changed files and per-file diffs. The diff SHALL be shown in read-only form.

#### Scenario: Committed and uncommitted changes
- **WHEN** the user selects a worktree with one committed and one uncommitted change
- **THEN** both files appear in its diff against the base

### Requirement: Flag files changed in more than one worktree
The dashboard SHALL flag every file that is changed, against each worktree's base, in two or more worktrees, and SHALL show which worktrees change it.

#### Scenario: Two agents edit the same file
- **WHEN** worktrees A and B both change `Sources/App.swift`
- **THEN** the file is flagged in both rows and the flag names A and B

### Requirement: Preview conflicts between worktrees
The user SHALL be able to preview, for two worktrees or for one worktree and its base, the paths that would conflict if both were merged, including uncommitted changes, without changing any branch, index or working tree. When the installed Git cannot compute the preview, the dashboard SHALL say the preview is unavailable.

#### Scenario: Conflicting edits
- **WHEN** worktrees A and B change the same lines of a file and the user previews conflicts between them
- **THEN** the file is listed as conflicting and no worktree changes

#### Scenario: No conflicts
- **WHEN** the changes of A and B do not overlap
- **THEN** the preview reports no conflicts

### Requirement: Merge a worktree into its base
The user SHALL be able to merge a worktree's branch into its base after confirming. The merge SHALL run in the worktree that has the base checked out, and SHALL be refused with an explanation when no worktree has the base checked out, that worktree has uncommitted changes, or the source worktree has uncommitted changes.

#### Scenario: Clean merge
- **WHEN** the user confirms merging worktree A into `main`, which is checked out and clean in the main worktree
- **THEN** A's branch is merged into `main` and both worktrees refresh

#### Scenario: Uncommitted changes in the source
- **WHEN** worktree A has uncommitted changes and the user tries to merge it
- **THEN** the merge is refused and says the changes must be committed or discarded first

### Requirement: Rebase a worktree onto its base
The user SHALL be able to rebase a worktree's branch onto its base after confirming. The rebase SHALL run in that worktree and SHALL be refused when the worktree has uncommitted changes.

#### Scenario: Rebase a branch that is behind
- **WHEN** worktree A is 2 commits behind its base and the user confirms a rebase
- **THEN** A's commits are replayed on top of the base and A is no longer behind

### Requirement: Squash a worktree into one commit on its base
The user SHALL be able to land all of a worktree's commits as one new commit on its base, with a message the user can edit before confirming. The same preconditions as merging SHALL apply.

#### Scenario: Squash three commits
- **WHEN** worktree A has 3 commits ahead of `main` and the user confirms a squash with a message
- **THEN** `main` gets one new commit with A's combined changes and that message, and A's branch is unchanged

### Requirement: Cherry-pick selected commits onto the base
The user SHALL be able to select one or more of a worktree's commits that are not on its base and apply them to the base after confirming, in their original order. The same preconditions on the base worktree as merging SHALL apply.

#### Scenario: Pick one of three commits
- **WHEN** the user selects the second of A's three commits and confirms
- **THEN** only that commit is applied to the base

### Requirement: Discard a worktree and delete its branch
The user SHALL be able to remove a worktree and delete its branch after confirming. The confirmation SHALL state the number of uncommitted files and unmerged commits that will be lost from view. The main worktree and locked worktrees SHALL NOT be discarded, and a worktree open in a Commit+ window SHALL NOT be discarded until that window is closed.

#### Scenario: Discard a worktree with changes
- **WHEN** worktree A has 2 uncommitted files and 1 unmerged commit and the user confirms discarding it
- **THEN** the worktree folder is removed, its branch is deleted and the row disappears

#### Scenario: Main worktree
- **WHEN** the user selects the main worktree
- **THEN** the discard action is not offered

#### Scenario: Worktree open in a window
- **WHEN** worktree A is open in its own Commit+ window and the user chooses to discard it
- **THEN** the discard is refused with a message to close that window first

### Requirement: Warn about files a discard cannot keep
Untracked files the discard safety copy cannot keep SHALL be named in the discard confirmation as files Undo cannot restore. The discard SHALL be refused if such files appear after the user confirmed.

#### Scenario: Untracked file too large for the safety copy
- **WHEN** worktree A holds an untracked file over the snapshot size limit and the user chooses to discard it
- **THEN** the confirmation names that file and says Undo cannot restore it

### Requirement: Stop and hand over when a land action conflicts
When a merge, rebase, squash or cherry-pick stops on conflicts, the dashboard SHALL leave the affected worktree in Git's conflict state, open or bring forward the repository window of that worktree so the user can resolve it with the existing conflict tools, and SHALL NOT register an undo action.

#### Scenario: Merge conflict
- **WHEN** merging worktree A into `main` stops with conflicts
- **THEN** the window of the worktree that has `main` checked out comes forward with the conflicts shown, and no undo action is added

### Requirement: Undo dashboard land actions
Every land action that succeeds SHALL be undoable through the existing undo system, and SHALL be recorded in the repository's Audit tab. Undo SHALL check that the affected branch tips, worktree and working tree are still as the action left them, and SHALL refuse with an explanation when they are not.

#### Scenario: Undo a merge
- **WHEN** the user undoes a merge of A into `main` and `main` has not moved since
- **THEN** `main` returns to its previous commit

#### Scenario: Undo after the base moved
- **WHEN** `main` received another commit after the merge
- **THEN** undo is refused and explains that the branch has changed

#### Scenario: Undo a discard
- **WHEN** the user undoes discarding worktree A that had uncommitted changes
- **THEN** A's folder, branch and uncommitted changes are restored

### Requirement: Keep other windows in step
After a land action or its undo, every open repository window of the affected worktrees SHALL refresh through the normal repository refresh flow, keeping their selection and scroll position.

#### Scenario: Merge while both windows are open
- **WHEN** the user merges A into `main` from the dashboard while windows of A and the main worktree are open
- **THEN** both windows show the new state without the user refreshing
