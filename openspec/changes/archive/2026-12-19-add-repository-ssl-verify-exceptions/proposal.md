# Proposal

## Why

Some HTTPS Git servers use certificates that the system does not trust. Users need a safe, discoverable way to work with those remotes without weakening certificate verification for other hosts.

## What Changes

- Add an Advanced repository setting for one selected HTTPS remote origin.
- Require confirmation with a man-in-the-middle warning before disabling verification.
- Display the covered origin and inherited SSL verification settings; restore verification by deleting only the repository-local URL-scoped key.
- Keep SSH and other unsupported remote schemes ineligible.

## Capabilities

### New Capabilities
- `repository-ssl-verification`: Manage repository-local, URL-scoped SSL verification exceptions.

### Modified Capabilities

## Impact

Affected areas are `GitStatusService`, Repository Settings, and XCTest coverage. No credential flow, global/system Git configuration, or Firebase behavior changes.
