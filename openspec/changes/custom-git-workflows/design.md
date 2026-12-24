# Design

## Context

See proposal.md for motivation. The facts that shape the approach:

- `GitFlowConfiguration` (schema 1) is stored in `<git common dir>/commitplus/git-flow.json`. A higher `schemaVersion` loads as `.invalid(.unsupportedVersion)`, so older apps already refuse a schema 2 file safely.
- `GitFlowTopicKind` is a four-case enum used in about 25 files; start points and targets are hardcoded in `baseBranch(for:)` and `GitFlowPlanner.finishPlan`.
- `GitFlowFinishPlan` has a primary and an optional secondary target. `GitFlowFinishCheckpoint` persists the plan and a phase (`primaryMerge`, `secondaryMerge`, `topicRebase`, `topicFastForward`), so a finish may be pending when the app is updated.
- Older apps write the cloud document with a full `setData` and reject unknown keys or versions. Sharing their document would cause errors on old devices and let them overwrite a custom workflow. The deployed rules also accept only `schemaVersion == 1`, a non-empty `developBranch`, and the two current strategies.
- `git merge --squash` never writes `MERGE_HEAD`, so `isMergeInProgress`, `merge --continue`, and `merge --abort` do not work for it.

## Goals / Non-Goals

**Goals:**
- One data-driven model used by planner, service, UI, and sync, with git-flow as ordinary data.
- Existing configurations and pending checkpoints behave the same after the update.

**Non-Goals:**
- Parent links between base branches. They have no effect in this change; a later parent-tracking change can add an optional field.
- Renaming internal `GitFlow*` types, files, notification names, or the synced `showGitFlow` setting. Only user-visible text changes.

## Decisions

### 1. Extend the existing types; do not add a second workflow engine
`GitFlowConfiguration` becomes schema 2 with `baseBranches: [GitFlowBaseBranch]` (`id`, `name`) and `topicTypes: [GitFlowTopicType]` (`id`, `name`, `prefix`, `color`, `startBranchID`, `finishTargetIDs`, `strategy`, `createsTag`). `isEnabled`, `roleDisplayMode`, `defaultStartDestination`, and the two cleanup flags stay as they are. `GitFlowTopicKind` is removed; plans carry the type's ID and display name.

Ownership does not change: `GitFlowPlanner` plans and validates, `GitFlowService` runs Git through `GitStatusService`, `MainWindowView+GitFlow` coordinates and registers undo, and `GitFlowConfigurationSyncController` syncs.

*Alternative:* keep the enum and add a `.custom` case. Rejected: every switch would need two paths.

### 2. Stable IDs for references
Types refer to base branches by ID, so renaming an entry updates all its uses. Built-in entries use fixed IDs (`main`, `develop`, `production`, `feature`, `bugfix`, `release`, `hotfix`); custom ones use UUID strings. Fixed IDs keep today's colors and icons and drive the issue-type suggestion. Colors are a fixed set of named tokens mapped to system colors, so no arbitrary color is synced. Custom types share one generic icon.

### 3. Templates are actions, not stored state
A template is a function that produces base branches and topic types from the detected main branch. The configuration does not record which one was used, so there is no "modified template" state to maintain. `GitFlowConfiguration.detected(branches:)` picks the suggested template.

GitHub Flow defaults to squash and git-flow and GitLab Flow to merge commits. The GitLab template only labels Production; promoting main into Production stays a manual merge or pull request, and the template's description says so.

### 4. Convert on read, write on save
The decoder reads schema 1 into the new model in memory. Opening a repository does not rewrite the file, so trying the new version and going back is safe until the user saves (or a cloud workflow is applied). The store's load result also reports the stored version, which sync needs (decision 8).

### 5. Finish runs over a list of targets
`GitFlowFinishPlan` gets `targetBranches: [String]`, `strategy`, `commitMessage`, and the type's ID and name. The checkpoint becomes schema 2: a step (`merge`, `squash`, `rebase`, `fastForward`). The current target is the first one without a recorded result, so no separate index is stored. Each step also records the target's tip before it starts, which tells an unstarted step from a finished one after a crash. Legacy decoding maps `primaryMerge` and `secondaryMerge` to `merge`, and the rebase phases directly.

The order is always: integrate target 0, create tag, integrate remaining targets, clean up. `finish` and `resumeFinish` share one loop that continues from the checkpoint, replacing the current duplicate code. The tag step also runs for rebase and squash. Merge and tag messages keep their format (`Finish feature 'feature/x'`, `Release 2.0`), now from the type name.

Only merge commits allow several targets. Squash into several branches would create unrelated commits for the same change, and rebase can only make the topic linear on one target.

### 6. Squash steps and recovery
1. Before writing a checkpoint, refuse if the topic is already contained in the target.
2. Save the checkpoint with the target's current tip, check out the target, run `git merge --squash <topic>`, then `git commit -m <message>` so hooks and signing apply.
3. If the index matches `HEAD` after the squash, there is no net change: return to the topic branch, clear the checkpoint, and report nothing to finish.

**Resume**: require the target to be checked out and no unmerged paths. If the target is still at its recorded tip, commit the staged result. If it is exactly one commit ahead, with the recorded tip as its only parent and a clean working tree, accept that commit. Otherwise refuse and stay pending.

**Abort**: require the topic at its recorded tip and the target at its recorded or resulting tip. Then `reset --hard` the target to the recorded tip and check out the topic. This is safe because finish requires a clean working tree at the start; the only changes lost are from the finish itself, as with aborting a merge.

`finishGitFlow` currently opens File Status only when a merge or rebase is in progress. It must also do so when the checkpoint step is `squash` and unmerged paths exist.

### 7. Cleanup and undo use existing operations
After a squash, `git branch -d` refuses the branch, so cleanup uses `deleteValidatedMergedBranch(name:expectedTip:)`, which deletes only the exact tip and checks worktree use. Force deletion is not used.

Squash undo reuses `GitUndoOperation`: `resetHead` for the target, `deleteTag`, and `createLocalBranch`. Redo moves the targets forward to the recorded commits with `resetHead(expectedHead:)` for every strategy instead of integrating again, so the commits, and the tag on them, stay the same and undo works again afterwards. `GitFlowFinishResult` builds both operations and checks every branch before the first change. Rebase undo/redo gains the tag operations, and the confirmation text names the actual target instead of "Develop". All paths refresh through the existing `refreshAfterGitFlowMutation`.

### 8. A new cloud document
New path: `users/{uid}/gitWorkflowConfigurations/{repositoryID}`, with `schemaVersion` (1 for this path), `canonicalKey`, `isEnabled`, `roleDisplayMode`, `definition`, and `updatedAt`. `definition` is a JSON string holding base branches and topic types, limited to 32,768 characters.

Firestore rules cannot loop over list items, so nested lists could not be checked properly anyway. A size-limited string gives a hard limit and a simple rule. The app fully validates the definition with `GitFlowPlanner.validate` before applying it, and only the owner can read the document.

Reconcile order: pending local edit → new document → older document (only if the local file is missing or schema 1) → local seed. Importing the older document marks the upload pending before saving, so a failed upload is retried. The app never writes to the older path.

*Alternatives:* schema 2 in the same document (old apps would show errors and overwrite it); writing both documents (only works for git-flow-shaped workflows and creates two sources of truth).

To protect documents from future versions, the rules require that an update does not lower `schemaVersion`. The app also reads the version before uploading and reports an unsupported one.

### 9. Window scoping
`GitFlowMenuAction.start/finish` carry a topic type ID. `GitFlowCommandState`, published as a `FocusedValue`, includes the window's topic types, and `GitFlowCommandMenuContent` renders from it, so the menu always matches the key window. Actions still go through `WindowScopedNotification.post`, receivers still filter on their own window, and the receiver looks up the ID again and reports an unknown one.

### 10. Settings layout
The settings tab gets a Template menu, a Base Branches list, and a Topic Types list. Selecting a type opens an editor for its fields. The tab moves to its own view file instead of growing `RepositorySettingsSheetView`; the sheet keeps the draft and save flow. `CreateGitFlowDevelopBranchSheet` becomes a general "create base branch" sheet.

## Risks / Trade-offs

- [The app ships before the rules are deployed; every read and upload is denied] → Rules deployment is a release blocker. Local workflows keep working and edits stay pending.
- [Account deletion leaves the new documents behind] → Update the account deletion function in `../landing-page` and deploy it before release.
- [Refactoring finish/resume breaks existing recovery] → Keep the existing phase 1–6 test cases as regression tests, and add fixtures of real schema 1 configurations and checkpoints before refactoring.
- [Old and new app versions no longer sync with each other] → Accepted; edits made in an old version after the import are not carried over. State it in the release notes.
- [Renaming "Git Flow" to "Workflow" makes it harder to find] → The template keeps the git-flow name and the settings text mentions it.
- [A squashed branch is hard to recover once deleted] → Deletion requires the exact integrated tip, and undo recreates the branch.

## Migration Plan

1. In `../landing-page`, add rules for the new path (same owner and Pro checks as the existing one) and add the collection to account deletion. Review the diff and, with explicit authorization, deploy rules only, then the one affected function.
2. Release the app. Local files convert on read; cloud copies are imported on first sync.
3. Update the website's Git Flow page.

**Rollback:** the older cloud documents are never changed, so an older app keeps syncing with them. A local file already saved in schema 2 shows as unsupported there and must be set up again. The new rules can stay deployed.
