# Spec Delta

## Purpose

Covers starting and finishing topic branches according to the repository's configured workflow, including integration strategies, tags, recovery from interrupted finishes, and undo.

## ADDED Requirements

### Requirement: Commands follow the configured topic types
The system SHALL show Start and Finish commands for exactly the configured topic types, in configured order, in the menu bar, sidebar, and dashboard. Menu bar commands SHALL reflect and affect only the repository in the key window.

#### Scenario: Two repositories with different workflows
- **WHEN** the key window changes from a git-flow repository to a GitHub Flow repository
- **THEN** the menu shows only the second repository's topic types, and a chosen command runs only there

#### Scenario: Current branch decides Finish
- **WHEN** the current branch is `docs/readme` and Docs uses prefix `docs/`
- **THEN** only Finish Docs is enabled

#### Scenario: Topic type removed before the command runs
- **WHEN** a command refers to a topic type that is no longer configured
- **THEN** no branch is changed and the user is told that the workflow changed

### Requirement: Starting a topic
The system SHALL create the topic branch from its type's start branch with the type's prefix, in the current working copy or a new worktree, with the same safety checks for every topic type.

#### Scenario: Start a custom type
- **WHEN** a user starts Docs named `readme` and Docs starts from `main`
- **THEN** branch `docs/readme` is created at the tip of `main`

#### Scenario: Unsafe to start
- **WHEN** the start branch is missing, the new branch exists, another Git operation is unfinished, or the current working copy has changes and is the destination
- **THEN** no branch is created and the reason is shown

### Requirement: Finishing into ordered targets
With the merge commit strategy, the system SHALL merge the topic branch into each finish target in configured order, always creating a merge commit.

#### Scenario: Three targets
- **WHEN** a type finishes into `main`, `staging`, and `develop`
- **THEN** the topic is merged into each of them in that order

#### Scenario: Target unavailable
- **WHEN** any finish target is missing or checked out in another worktree
- **THEN** finish stops before changing any branch and names the target

### Requirement: Squash finish
With the squash strategy, the system SHALL add the topic's changes to its single target as one new commit with a message the user can edit before finishing.

#### Scenario: Squash several commits
- **WHEN** a user finishes a topic with three commits using squash and a custom message
- **THEN** the target gains exactly one non-merge commit with that message and the topic's combined changes

#### Scenario: Empty message
- **WHEN** the squash message is empty
- **THEN** Finish is unavailable

#### Scenario: Nothing to integrate
- **WHEN** the topic has no changes that are not already in the target
- **THEN** no commit is created, all branches stay as they were, and the user is told there is nothing to finish

### Requirement: Rebase finish
With the rebase strategy, the system SHALL rebase the topic onto its single target and then fast-forward the target.

#### Scenario: Linear history
- **WHEN** a user finishes a topic using rebase after its target gained new commits
- **THEN** the target contains the topic's commits on top of its own, without a merge commit

### Requirement: Strategy can be changed for one finish
The system SHALL preselect the topic type's strategy in the Finish sheet and SHALL let users choose another strategy for that finish when the type has one target.

#### Scenario: Override once
- **WHEN** a user finishes a squash topic using a merge commit instead
- **THEN** that finish uses a merge commit and the saved strategy stays squash

#### Scenario: Several targets
- **WHEN** the topic type has more than one finish target
- **THEN** the sheet shows merge commit without other choices

### Requirement: Tag on finish
When enabled, the system SHALL create an annotated tag at the first target's new tip, for any strategy. The name SHALL default to the branch name without its prefix and be editable in the Finish sheet.

#### Scenario: Tag after squash
- **WHEN** a user finishes `ship/2.0` with squash and tagging enabled
- **THEN** annotated tag `2.0` points to the new squash commit

#### Scenario: Tag name unavailable
- **WHEN** the tag name is invalid or already exists
- **THEN** finish stops before changing any branch

### Requirement: Source branch cleanup
When local branch deletion is chosen, the system SHALL delete the topic branch after all targets are integrated, only if the branch still points to the commit that was integrated.

#### Scenario: Delete after squash
- **WHEN** a squash finish succeeds with deletion chosen
- **THEN** the topic branch is deleted even though Git does not consider it merged

#### Scenario: Branch moved during finish
- **WHEN** the topic branch gained a commit after it was integrated
- **THEN** the branch is kept and a warning is shown

### Requirement: Interrupted finishes can be resumed or aborted
When a finish stops on a conflict or error, the system SHALL keep its state across app restarts and offer Resume and Abort. Both SHALL use the workflow as it was when the finish began. Starting or finishing another topic SHALL be blocked until then.

#### Scenario: Finish stops on a conflict
- **WHEN** a finish stops on a conflict
- **THEN** the Finish sheet closes and File Status shows the conflicted files

#### Scenario: Resume after a squash conflict
- **WHEN** a squash finish conflicts and the user resolves and stages the files, then resumes
- **THEN** the squash commit is created with the chosen message and the remaining steps complete

#### Scenario: Resume with unresolved conflicts
- **WHEN** the user resumes while files are still in conflict
- **THEN** nothing is committed and the finish stays pending

#### Scenario: User committed the resolution manually
- **WHEN** the user resolves a squash conflict, commits it in File Status, and then resumes
- **THEN** that commit is accepted as the squash commit and no second commit is created

#### Scenario: Abort a squash conflict
- **WHEN** the user aborts a conflicted squash finish
- **THEN** the target returns to its original commit and the unchanged topic branch is checked out

#### Scenario: Branch moved before abort
- **WHEN** a changed target no longer points to the commit recorded by the finish
- **THEN** abort is refused, no branch is changed, and the finish stays pending

#### Scenario: Workflow edited while a finish is pending
- **WHEN** a user changes the topic type's targets and then resumes the pending finish
- **THEN** the finish continues with its original targets

#### Scenario: Finish interrupted before the app was updated
- **WHEN** a finish started in an earlier version is pending after the update
- **THEN** it can be resumed or aborted

### Requirement: Undo and redo of start and finish
The system SHALL register undo after a start or finish succeeds. Undoing a finish SHALL restore all targets, remove the created tag, and restore the topic branch. Undo and redo SHALL be refused without changes when the affected branches have moved.

#### Scenario: Undo a squash finish
- **WHEN** a user undoes a squash finish that created a tag and deleted the topic branch
- **THEN** the target returns to its previous commit, the tag is removed, and the topic branch is back at its original commit

#### Scenario: Redo a squash finish
- **WHEN** a user redoes that finish
- **THEN** the target points to the same squash commit as before the undo

#### Scenario: Target moved
- **WHEN** the target gained a commit after the finish and the user chooses undo
- **THEN** undo is refused and no branch or tag is changed

### Requirement: Issue branches use configured topic types
When a branch is created from an issue, the system SHALL offer the configured topic types and a plain branch, except a type kept from the built-in Release type, whose topics are named after versions.

#### Scenario: Bug issue with a Bugfix type
- **WHEN** the issue is a bug and the workflow still has the built-in Bugfix type
- **THEN** Bugfix is preselected

#### Scenario: No matching built-in type
- **WHEN** the workflow has only custom topic types
- **THEN** the first configured type is preselected
