# Proposal

## Why

The Commit+-funded AI provider sees almost no use and costs ongoing work to run: metering, credit accounting, and service upkeep. Users already have on-device AI, their own API keys, and connected accounts.

## What Changes

- **BREAKING**: remove the Commit+ AI provider, its usage display, and its client code from the app.
- Commit-message generation no longer requires a Commit+ plan with any provider.
- A saved Commit+ AI selection falls back to Apple Intelligence.
- Website pricing, FAQ, and terms stop advertising Commit+ AI (`../landing-page`).
- The service is shut down only after a release without the provider has been available for a transition period.

## Capabilities

### New Capabilities
- `ai-provider-sources`: which AI providers Commit+ offers.

### Modified Capabilities

## Impact

- App: provider registry and controller, AI settings and menus, access gates, build settings.
- Released versions keep calling the service until they update.
- Existing Pro subscribers lose a listed benefit and need notice.
