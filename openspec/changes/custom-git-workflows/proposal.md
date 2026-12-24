# Proposal

## Why

Git Flow in Commit+ supports one fixed model: a Main and a Develop branch, plus four topic kinds with built-in start points and finish targets. Repositories that use GitHub Flow (only `main`), GitLab Flow, a staging branch, or extra topic types cannot use Start and Finish at all, while competing clients such as Tower let users define the whole branch model.

## What Changes

- Replace the fixed Main/Develop pair with a list of one or more base branches.
- Replace the four fixed topic kinds with an editable list of topic types. Each type has a name, prefix, color, start branch, ordered finish targets, finish strategy, and a tag option.
- Add a **squash** finish strategy with an editable commit message, next to merge commit and rebase + fast-forward. It gets the same recovery (resume/abort) and undo/redo support.
- Allow tags for any topic type and any strategy, not only Release and Hotfix.
- Add git-flow, GitHub Flow, and GitLab Flow templates, and suggest one from the repository's existing branches.
- Convert existing configurations and interrupted finishes automatically, with the same behavior as before.
- Sync the new configuration through a new cloud document, so older app versions cannot read or overwrite it.
- Rename the user-visible feature from "Git Flow" to "Workflow" in the menu, sidebar, and settings, because it no longer describes only git-flow.
- **BREAKING** (downgrade only): once a configuration is saved by the new version, older app versions report the local file as unsupported. Older versions keep using their own cloud copy, and edits no longer sync between old and new versions.

Out of scope, for later changes: parent tracking and "behind parent" status, updating a topic from its parent, promoting one base branch into another, stacked branches/restack, pushing or deleting remote branches on finish, finishing through a pull request, and sharing a workflow with a team through a committed file.

## Capabilities

### New Capabilities

- `git-workflow-configuration`: defining a repository's workflow: base branches, topic types, templates, validation, and conversion of older configurations.
- `git-workflow-topics`: starting and finishing topic branches according to the configured workflow, including strategies, tags, recovery, and undo.
- `git-workflow-sync`: syncing a repository's workflow across devices, including compatibility with older app versions.

### Modified Capabilities

None. The current Git Flow behavior has no spec under `openspec/specs/`.

## Impact

- **Models/services**: `GitFlowConfiguration`, `GitFlowTopicKind`, `GitFlowBranchRole`, `GitFlowStartPlan`, `GitFlowFinishPlan`, `GitFlowFinishCheckpoint`, `GitFlowPlanner`, `GitFlowService`, `GitFlowBranchRoleResolver`, `GitFlowConfigurationStore`.
- **UI**: the Git Flow tab in `RepositorySettingsSheetView`, Start/Finish sheets, dashboard, sidebar section and branch labels, Git Flow menu, and Jira issue branch targets (`IssueBranchTarget`).
- **Cloud**: `GitFlowConfigurationSyncController`, `FirestoreGitFlowConfigurationStore`, and `GitFlowCloudConfiguration` here. In `../landing-page`: Firestore rules for the new document path, and account deletion for the new collection. Both must be deployed before the app release.
- **Plans**: unchanged. The existing `gitFlow` feature key still gates the feature (Free: public and local repositories; Pro: all). Access is decided in the app, so there is no remote policy dependency.
- **Website**: the Git Flow feature page in `../landing-page` needs new copy at release.
