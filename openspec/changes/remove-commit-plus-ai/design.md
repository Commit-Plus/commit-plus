# Design

## Context

Commit+ AI was the only provider with `requiresProAccess`, so it was the only reason commit-message generation was gated.

## Decisions

- Delete the provider rather than hide it behind a flag; git history keeps it.
- Remove the commit-message access gate. The remaining gate (conflict resolution) is renamed `AIAccessGateModifier`.
- No settings migration: an unknown saved provider ID already falls back to Apple Intelligence.
- Keep `PlanFeature.aiCommitMessage`, now unused by the app, so published feature policies keep decoding the same way.

## Risks / Trade-offs

- [Older app versions lose the service when it stops] → release first, announce, then stop it.
- [Subscriptions offer little beyond sync] → revisit pricing before the website change.

## Migration Plan

1. Release the app without Commit+ AI.
2. Update the website and notify subscribers.
3. After the transition period, stop and delete the service, with explicit authorization for each production step.
