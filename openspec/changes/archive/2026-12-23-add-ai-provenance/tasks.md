## 1. Detection

- [x] 1.1 Rule model, defaults, pattern translation and local store
- [x] 1.2 `GitStatusService+AIProvenance`: annotate hashes; provenance arguments in every History log
- [x] 1.3 Unit and integration tests for rules, annotation, filtering, search and paging

## 2. UI

- [x] 2.1 History badge, commit detail badge and Blame badge
- [x] 2.2 History filter control
- [x] 2.3 AI settings: trailer toggle and rule editor

## 3. Trailer

- [x] 3.1 Add the trailer in `AIProviderController.generateCommitMessage`, with tests

## 4. Validation

- [x] 4.1 Run `AIProvenanceTests`, `AIProvenanceIntegrationTests`, `HistoryPaginationTests`, `HistoryViewTests`, `AICommitMessageTests`
- [x] 4.2 Review History, details and settings in the running app (the Blame badge and the filter menu were not opened by hand)
