# Proposal

## Why

Few users are willing to sign in and subscribe to Commit+ Pro. A one-time purchase that unlocks the local Pro features with a license key, with no account, removes both barriers for people who only need a Git client on their own Mac.

## What Changes

- New **Pro Lifetime** product, sold once through Polar, delivered as a license key valid on up to 3 Macs.
- The app activates, validates, and deactivates keys directly against Polar's public license-key endpoints. No Commit+ account and no new Firebase backend.
- A valid license unlocks every Pro feature that runs locally, including bring-your-own-key AI providers, Repository AI workflows, and AI conflict resolution.
- A license does not include Commit+ Cloud sync or Commit+ AI quota. Both stay tied to a Pro account subscription.
- Pro features stop requiring sign-in when a license is active, including Jira Issues.
- Upgrade prompts offer the lifetime purchase and license-key entry next to the existing subscription path.
- The website sells the lifetime product without sign-in (work in `../landing-page`).
- "Lifetime" means every future app update. It does not include cloud services.
- Proposed price: $59 USD, 999,000–1,199,000 VND (final VND figure is set in Polar, not in the app).

## Capabilities

### New Capabilities

- `lifetime-license`: entering, activating, validating, storing, and deactivating a lifetime license key, including offline and revocation behavior.
- `license-pro-access`: what a licensed Mac can and cannot use, how it combines with a Commit+ account, and how the purchase is offered.

### Modified Capabilities

None. Existing Pro gates (for example in the ChatGPT and Codex provider specs) keep their requirements; a license is another way to hold Pro access.

## Impact

- App: entitlement and feature-access call sites, upgrade and login-required prompts, Settings, Jira connection ownership, AI provider access, a new license client and Keychain store, two non-secret Polar identifiers in the build configuration.
- `../landing-page`: lifetime product on the pricing page, account-free checkout, pricing API, success page, discount scoping, refund and terms text.
- Polar: a one-time product with a license-key benefit (activation limit 3), in sandbox and production.
- No Firestore rules, index, Cloud Functions, or feature-policy changes.
- The source is AGPL, so the license check can be removed by anyone who builds from source. This is accepted; no DRM is planned.
