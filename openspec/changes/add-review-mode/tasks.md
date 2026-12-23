## 1. Engine

- [x] 1.1 Review diff models, raw patch parser and unit identity
- [x] 1.2 `GitStatusService+Review`: load a review for uncommitted changes and for a branch
- [x] 1.3 Accept, unaccept and reject with undo entries and stale-content checks
- [x] 1.4 `GitStatusService+ReviewSplit`: build trees, commit groups, roll back, undo
- [x] 1.5 Risk rules, evaluator and local stores for rules, expected area and marks
- [x] 1.6 Rule-based grouping, AI context with secret redaction, and group response decoding
- [x] 1.7 Unit and integration tests

## 2. UI

- [x] 2.1 `PlanFeature.reviewMode`, controller, window and entry points
- [x] 2.2 File list, diff with hunk actions, risk badges and progress
- [x] 2.3 Split view
- [x] 2.4 AI actions
- [x] 2.5 Risk rule editor and expected area

## 3. Validation

- [x] 3.1 Run `ReviewModelTests`, `ReviewIntegrationTests`, `ReviewControllerTests`, `FeatureAccessPolicyTests`
- [x] 3.2 Review the windows and flows in the running app
- [ ] 3.3 List review mode on the pricing page in `../landing-page` with the release
