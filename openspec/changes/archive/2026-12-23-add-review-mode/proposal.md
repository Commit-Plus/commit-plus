## Why

Agent-generated changes are large and mix several intents. Reading them file by file is slow, risky edits are easy to miss, and the result is often one huge commit (GitHub #96).

## What Changes

- Add a Review window for a working tree's uncommitted changes, or for a branch and its uncommitted changes against its base.
- Flag risky changes with editable rules, each with an explanation.
- Accept (stage) or reject (discard, undoable) single hunks, and mark hunks as reviewed.
- Split uncommitted changes into several commits in one flow.
- With an AI provider: explain a hunk or file, summarize the change, suggest groups and write a message per group.

Out of scope: syncing review state or rules, team-shared rules, line-level splitting, splitting changes that are already committed.

## Capabilities

### New Capabilities
- `review-mode`: reviewing, selectively accepting and splitting large changes.

### Modified Capabilities

None.

## Impact

- New models, `GitStatusService+Review*.swift`, a review controller, window and views.
- Entry points in the Repository menu, File Status and the Worktree Dashboard.
- `PlanFeature.reviewMode` in `FeatureAccessMatrix` (Pro). The pricing page in `../landing-page` must list it when the feature is released. No Firebase change.
