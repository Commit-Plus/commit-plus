# Design

## Context

- Gates call `FeatureAccessController.decision(for:entitlement:repositoryVisibility:)` with `AccountSessionController.entitlement`.
- That same `entitlement` also decides cloud sync (`settingsSyncEnabled`, `cloudSyncUID`) and Commit+ AI (`CommitPlusAISelectionPolicy` in `macgitApp`).
- Many call sites check `account == nil` before evaluating the gate and ask for sign-in; `macgitApp` passes `.free` to the BYOK gate when signed out.
- `JiraConnectionController` stores its connection under the Commit+ UID and refuses to connect without one.
- The website uses Polar for subscriptions and only treats the monthly and annual products as Pro (`isProProduct`).
- Subscriptions already allow 3 devices.

## Goals / Non-Goals

**Goals:** account-free activation; one place that decides local Pro access; cloud services unaffected.

**Non-Goals:** DRM or tamper resistance; new Firebase backend; linking a license to an account; upgrading or crediting existing subscriptions; team licenses; URL-scheme activation.

## Decisions

### Two entitlements, one owner
`AccountSessionController` keeps `entitlement` (account only) and publishes a new `featureEntitlement`: the account entitlement if it has Pro access, else a Pro entitlement with source `.license` if the license is usable, else the account entitlement. Feature gates move to `featureEntitlement`; sync and Commit+ AI stay on `entitlement`.

Alternative: merge the license into `entitlement`. Rejected: every cloud path would need a new exclusion, and a missed one leaks paid cloud service.

### License state in its own controller
A `LicenseController` in `macgit/App` owns activation, revalidation, grace period, and deactivation, with a `PolarLicenseClient` (URLSession) and a Keychain store, both behind protocols. `AccountSessionController` observes it to compute `featureEntitlement`. State is read from Keychain synchronously at launch so licensed users never see a Free flash.

### Call Polar directly
Use `/v1/customer-portal/license-keys/{activate,validate,deactivate}`, which need no token. Validate sends `organization_id`, `activation_id`, and `benefit_id`; activate is followed immediately by validate so a key from another benefit is rejected (and its activation released). Organization and benefit IDs are public values supplied through Info.plist, sandbox for Debug and production for Release.

Alternative: proxy through Cloud Functions. Rejected: adds backend, cost, and deployment for no security gain while the source is open.

### Sign-in prompts follow the decision
Call sites evaluate the gate first and ask for sign-in or upgrade only when denied with `.requiresPro`. Flows that are free but require sign-in today (for example repository chat) keep requiring it for unlicensed users.

### Jira owner key without an account
The owner key is the Commit+ UID when signed in, else a fixed local key when licensed. A signed-in user with no connection of their own sees the local one, so signing in does not hide it.

### UI
A License section in Settings, reachable signed out, holds key entry, masked key, status, and Deactivate. `ProUpgradeSheet` and `AICommitMessageLoginRequiredSheet` gain "Buy Lifetime" and "Enter License Key". Sheets are presented in the originating window; no notification-driven commands are added.

### Website
The pricing page links a separate lifetime checkout link (success URL `/checkout/license`, discount codes disabled) without Commit+ sign-in, hidden until configured. Polar emails the key and provides the customer portal; enable customer deactivation on the benefit. `/api/pricing` adds the one-time price (USD and VND).

## Risks / Trade-offs

- [Promotion codes with no product restriction would discount lifetime] → restrict discounts to the subscription products before launch.
- [A buyer loses a Mac and cannot free its slot] → verify in sandbox that the Polar customer portal can remove activations; if not, support removes them from the Polar dashboard and the limit message says so.
- [Refund leaves the key working] → verify that refunding revokes the benefit in sandbox; document the step in the refund procedure.
- [Lifetime cannibalizes subscriptions] → price at about twice the annual plan; sync and Commit+ AI stay subscription-only.
- [Some gate is missed and still reads account entitlement] → tests cover each `PlanFeature`, plus a search for remaining `.entitlement` call sites.
- [Keychain state can be edited, or the check removed from a fork] → accepted.

## Verified API behavior

`activate` returns 200 with the activation `id`, 403 `NotPermitted` (limit, revoked, disabled, expired), or 404. `validate` returns 200 with `status: granted`, or 404 `ResourceNotFound` for unknown, revoked, disabled, expired, wrong benefit, or unknown activation. `deactivate` returns 204 or 404. Customers can remove activations in the portal only when the benefit enables it. Exercised in sandbox: the fourth activation returns 403 `NotPermitted` with "License key activation limit already reached"; a wrong `benefit_id` and a removed activation return 404 `ResourceNotFound`; `deactivate` returns 204, then 404. Still unverified: removing an activation from the customer portal, and whether a refund revokes a one-time key (the documentation does not say).

## Migration Plan

1. Create the sandbox product and benefit; build and verify the app against sandbox.
2. Create the production product and benefit.
3. Release the app version that accepts keys.
4. Only then publish the website purchase button, so no key is sold before it can be used.

Rollback: hide the purchase button. Keep validation working; sold licenses must stay usable.

## Open Questions

- Final VND price within 999,000–1,199,000 (set in Polar; no code impact).
