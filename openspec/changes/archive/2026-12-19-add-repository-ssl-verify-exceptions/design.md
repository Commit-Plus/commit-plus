# Design

## Ownership

`GitStatusService+SSLVerification.swift` owns Git config reads and local mutations, with `GitStatusService+Remote.swift` exposing both fetch (`git remote get-url`) and push (`git remote get-url --push`) remote URLs. A pure `HTTPSRemoteOrigin` value type parses and normalizes URLs so matching is independently testable: hostnames are lowercased, IDNs are normalized to ASCII punycode (`xn--...`) as required by Git `urlmatch`, IPv6 literals remain bracketed, userinfo and path are stripped, and default port `:443` is omitted while non-default ports are preserved.

`RepositorySettingsSheetView` presents SSL verification state in its Advanced section and drives refreshes via `.task(id:)` keyed on the selected remote and its fetch/push URLs so stale refreshes are cancelled and errors clear cleanly. Mutations route through the owning repository window coordinator callback in `MainWindowView+Sheets.swift`, which runs `GitStatusService.shared.setRepositorySSLVerificationException`, refreshes `SyncState`, and posts `.repositoryDidChange`.

## Config Semantics & UI Behavior

The setting is immediate and independent of the general Save button. Enabling first presents a confirmation alert naming the exact origin (`https://host[:port]/`) and describing the man-in-the-middle risk; action buttons are disabled while a mutation runs. Only HTTPS URLs are eligible; when a remote's `pushurl` resolves to a different HTTPS origin than its fetch URL, both origins are surfaced separately, and non-HTTPS fetch or push endpoints are noted clearly.

Effective verification state is queried with `git config --type=bool --get-urlmatch http.sslVerify <targetURL>` (using a password-free target URL), and the managed local key is read with `--local --type=bool --get` and removed with `--local --unset-all` so Git boolean synonyms and multi-valued keys behave reliably. Matching inherited (`global`, `system`, `command`) and other matching repository/worktree entries (such as unscoped `http.sslVerify`, non-canonical host casing or missing trailing slash, or `worktree` overrides) are parsed via `git config -z --show-origin --show-scope --get-regexp` (handling spaces and bare implicit-`true` keys) and filtered to entries that match the selected remote URL.

No undo entry is appropriate for this security setting; restore is an explicit inverse action. Credential handling is unchanged. Custom CA support is later work and out of scope.

## Testing

Cover normalization and matching with unit cases and use temporary repositories for Git config integration, isolated with temporary `GIT_CONFIG_GLOBAL` and `GIT_CONFIG_NOSYSTEM=1`: default port `:443` normalization and custom-port isolation, IPv6 and punycode/IDN hosts, spaces/special characters, Git boolean synonyms and implicit `true`, multi-valued `--unset-all`, multiple remotes sharing a host, distinct `pushurl` handling, pre-existing non-canonical local rules, unrelated global host filtering, more-specific global URL precedence, idempotent removal, and service-level SSH rejection.
