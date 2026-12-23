# review-mode Specification

## Purpose
Lets users understand large changes, accept or reject them piece by piece, and turn them into a readable series of commits.

## Requirements

### Requirement: Open a review

The system SHALL open a Review window for a worktree from the Repository menu, File Status and the Worktree Dashboard. The review SHALL cover uncommitted changes, including untracked files, or the branch with its uncommitted changes against its base.

#### Scenario: Uncommitted changes
- **WHEN** the user chooses Review Changes in a repository with staged, unstaged and untracked files
- **THEN** the window lists all of them with their hunks

#### Scenario: Agent branch
- **WHEN** the user opens a review from a Worktree Dashboard entry
- **THEN** the review shows the branch against its base and offers no accept, reject or split action

### Requirement: Gate review mode by plan

The system SHALL offer review mode to Pro users and SHALL show the upgrade sheet to others instead of opening the window.

#### Scenario: Free user
- **WHEN** a Free user chooses Review Changes
- **THEN** the upgrade sheet is shown

### Requirement: Highlight risky changes

The system SHALL mark files and hunks that match an enabled risk rule, with the rule's severity and an explanation. Built-in rules SHALL cover deleted or skipped tests, build and CI configuration, lockfiles, entitlements and property lists, possible secrets, very large hunks, public API changes, and files outside a configurable expected area.

#### Scenario: Test disabled
- **WHEN** a hunk adds a call that skips a test
- **THEN** the hunk and its file show a risk badge that explains the match

#### Scenario: Outside the expected area
- **WHEN** the user sets the expected area to `Sources/Login` and a file elsewhere changed
- **THEN** that file is flagged

#### Scenario: Edited rules
- **WHEN** the user disables, changes or adds a rule
- **THEN** open reviews use the new rules

### Requirement: Accept and reject changes

The system SHALL let the user accept a hunk or file by staging it and reject it by discarding it from the working tree. Both SHALL be undoable. The system SHALL refuse to accept or reject content that changed after the review was loaded, and to redo a reject when the file changed after the undo.

#### Scenario: Accept a hunk
- **WHEN** the user accepts one of several hunks in a file
- **THEN** only that hunk is staged and it is shown as accepted

#### Scenario: Reject and undo
- **WHEN** the user rejects a hunk and then chooses Undo
- **THEN** the hunk is back in the file

#### Scenario: File changed meanwhile
- **WHEN** an agent edits a new file after it was loaded in the review and the user rejects it
- **THEN** nothing is discarded and the user is told to review it again

#### Scenario: Repeated code
- **WHEN** the user accepts a hunk in one of several identical functions while earlier hunks are not accepted
- **THEN** only that function changes in the index

#### Scenario: Redo after more work
- **WHEN** the user rejects a new file, undoes it, edits the file and chooses Redo
- **THEN** the redo is refused and the edited file is kept

### Requirement: Track review progress

The system SHALL let the user mark hunks and files as reviewed and SHALL show progress. Marks SHALL persist between launches on this Mac until the marked content changes.

#### Scenario: Reopen
- **WHEN** the user marks hunks as reviewed, closes the window and opens it again
- **THEN** unchanged hunks are still marked and changed hunks are not

### Requirement: Split changes into commits

The system SHALL let the user assign hunks and files to ordered groups with messages and create one commit per group. The last state of the files on disk SHALL NOT change. Unassigned changes SHALL remain uncommitted. If a commit fails, the system SHALL restore the original HEAD and index.

#### Scenario: Hunks of one file in different commits
- **WHEN** two hunks of a file are in different groups and the user creates the commits
- **THEN** each commit contains only its hunk and the working files are unchanged

#### Scenario: Hook rejects a commit
- **WHEN** a pre-commit hook fails on the second commit
- **THEN** no new commit remains, staged changes are as before, and the error is shown

#### Scenario: Undo a split
- **WHEN** the user undoes a split
- **THEN** the new commits are removed from the branch and their changes are staged

### Requirement: Assist the review with AI

The system SHALL offer to explain a hunk or file, summarize the change with points to double-check, suggest groups, and write a message for each group with the selected provider. It SHALL send only diff content and SHALL leave out hunks that look like they contain secrets. Without an available provider, everything else SHALL keep working.

#### Scenario: Suggest groups
- **WHEN** the user asks for suggested groups
- **THEN** each hunk is in at most one group and the user can change the groups before committing

#### Scenario: Plan edited while waiting
- **WHEN** the user changes the commit plan while suggestions are being generated
- **THEN** the plan is kept and the user is asked before it is replaced

#### Scenario: Possible secret
- **WHEN** a hunk matches a built-in secret pattern
- **THEN** its content is not part of any AI request

#### Scenario: No provider
- **WHEN** no AI provider is available
- **THEN** AI actions explain why they are unavailable and grouping by kind still works
