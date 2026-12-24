# Tasks

## 1. Model, conversion, and validation

- [x] 1.1 Add fixtures of real schema 1 configurations and pending finish checkpoints (merge primary, merge secondary, rebase, fast-forward) to `macgitTests`, and verify they decode with the current code
- [x] 1.2 Add `GitFlowBaseBranch`, `GitFlowTopicType`, and color tokens; move `GitFlowConfiguration` to schema 2 with schema 1 decoding; verify in new `GitWorkflowConfigurationTests` that fixtures convert to equivalent workflows and schema 2 round-trips
- [x] 1.3 Make `GitFlowConfigurationStore` report the stored schema version and not write on read; verify in `GitWorkflowConfigurationTests` that loading leaves the file unchanged and a newer version is rejected
- [x] 1.4 Add the three templates and template detection; verify each detection and template scenario in `GitWorkflowConfigurationTests`
- [x] 1.5 Update `GitFlowPlanner` validation (limits, duplicate names, prefixes, references, single target for squash/rebase) and type lookup with base branch precedence; verify each rule in `GitWorkflowConfigurationTests`

## 2. Start and finish engine

- [x] 2.1 Replace `GitFlowTopicKind` in start plans and `GitFlowService.start` with topic types; verify the existing Phase 1 and Phase 4 tests pass and a custom type starts from its configured branch
- [x] 2.2 Move `GitFlowFinishPlan` and `GitFlowFinishCheckpoint` to target lists and steps with legacy decoding; verify the fixtures from 1.1 decode to the right step and target
- [x] 2.3 Rework `finish`, `resumeFinish`, and `abortFinish` into one loop over targets, with tags for every strategy; verify existing Phase 2, 3, 5, and 6 tests pass, and add new `GitWorkflowFinishIntegrationTests` for three targets, rebase with tag, and resume/abort of legacy checkpoints
- [x] 2.4 Add squash finish with its message, nothing-to-finish checks, and exact-tip branch deletion; verify the squash and cleanup scenarios in `GitWorkflowFinishIntegrationTests`
- [x] 2.5 Add squash resume and abort; verify resolved, unresolved, manually committed, aborted, and moved-branch cases in `GitWorkflowFinishIntegrationTests`
- [x] 2.6 Register undo/redo for squash, tags on rebase, and any number of targets, with target names in the confirmation text; verify undo, redo, and refusal after branches move in `GitWorkflowFinishIntegrationTests`

## 3. Commands and UI

- [x] 3.1 Carry topic type IDs in `GitFlowMenuAction` and the topic list in `GitFlowCommandState`; render the menu, sidebar section, and dashboard from it, and report unknown IDs; verify with updated `GitFlowCommandStateTests`
- [x] 3.2 Use workflow names and colors for sidebar branch labels in all three display modes; verify with updated role resolver tests in `GitFlowLitePhase6Tests`
- [x] 3.3 Update the Finish sheet: ordered targets, strategy picker for single-target types, squash message, and tag for any type; open File Status on a squash conflict; verify with a build
- [x] 3.4 Move the settings tab to its own view with the template menu, base branch list, topic type list and editor, and validation messages; verify with a build
- [x] 3.5 Generalize the Develop creation sheet to any missing base branch; verify with updated `GitFlowDevelopBranchCreationTests`
- [x] 3.6 Offer configured types in `IssueBranchTarget`; verify the options and preselection in `IssueBranchNameSuggesterTests`
- [x] 3.7 Rename user-visible "Git Flow" text to "Workflow" except the template name, and update the Git Flow section in `README.md`; verify by searching for remaining user-visible strings
- [x] 3.8 Review the running app: settings at minimum and large sheet sizes, each template, a custom type, start and finish with all strategies, a squash conflict with resume and abort, and menus with two windows using different workflows; verify by recording the result of each check

## 4. Cloud sync

- [x] 4.1 Add the new cloud document encoding and strict decoding in the existing cloud model and Firestore store, keeping a read-only decoder for the older document; keep the `definition` JSON coding free of Firebase types and verify round-trip, size limit, malformed input, and newer versions in a new `GitWorkflowSyncTests` class that does not import Firebase; check the Firestore field mapping by source review, because `GitFlowConfigurationSyncTests` is skipped with the other Firebase tests
- [x] 4.2 Update `GitFlowConfigurationSyncController` with the reconcile order, one-time import, and protection of newer versions; verify every scenario of the sync spec with an in-memory cloud store in `GitWorkflowSyncTests`, including that the older copy is never written; update `GitFlowConfigurationSyncTests` so it compiles, and leave its skip in place
- [x] 4.3 In `../landing-page`, add rules for `gitWorkflowConfigurations` with rule test cases, and add the collection to account deletion with its unit test; verify by source review, field-by-field comparison with 4.1, and the function's TypeScript build (emulator tests are not run)

## 5. Integration check

- [x] 5.1 Run `xcodebuild test` with `-only-testing` for `GitWorkflowConfigurationTests`, `GitWorkflowFinishIntegrationTests`, `GitFlowLitePhase1Tests` to `GitFlowLitePhase6Tests`, `GitFlowCommandStateTests`, `GitFlowDevelopBranchCreationTests`, `GitWorkflowSyncTests`, and `IssueBranchNameSuggesterTests`; verify all pass
- [x] 5.2 Run `git diff --check` in both repositories; verify there is no output

## 6. Rollout

- [x] 6.1 With explicit user authorization, deploy the Firestore rules only, then the account deletion function only; verify CLI success for the intended project and targets before the app is released
- [x] 6.2 Update the Git Flow page in `../landing-page` for custom workflows; verify with that repository's build
