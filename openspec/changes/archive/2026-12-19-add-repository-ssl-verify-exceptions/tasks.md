# Tasks

## 1. Git configuration behavior

- [x] 1.1 Add a pure HTTPS remote origin parser normalizing scheme, host case, ASCII punycode IDNs, bracketed IPv6 literals, default port `:443`, userinfo/path stripping, and URL matching rules; verify with XCTest.
- [x] 1.2 Add GitStatusService reads (`--type=bool`, `--get-urlmatch`, `-z --show-origin --show-scope --get-regexp`), repository-local exact set (`--replace-all`) and unset (`--unset-all`), matching inherited/local/worktree entry reporting, and distinct `pushurl` support; verify behavior with temporary repository integration tests and isolated global config.

## 2. Repository settings UI

- [x] 2.1 Add the Advanced HTTPS verification control, fetch/push origin scope, effective state and matching inherited/local/worktree read-only display, origin-specific risk confirmation, `.task(id:)` refresh cancellation, error clearing, and in-flight disabled state; verify eligible and ineligible remote states.
- [x] 2.2 Route mutations through `MainWindowView+Sheets.swift` to refresh `SyncState`, post `.repositoryDidChange`, and reload the SSL verification state after successful setting changes.

## 3. Validation

- [x] 3.1 Run `xcodebuild -project macgit.xcodeproj -scheme macgit -destination 'platform=macOS' -only-testing:macgitTests/RepositorySSLVerificationIntegrationTests test` and confirm all focused tests pass.
- [x] 3.2 Run `openspec validate add-repository-ssl-verify-exceptions` and `git diff --check`, and review the final diff for unintended configuration scope.

## 4. Manual UI review

- [x] 4.1 Launch the app and review the Advanced settings section at relevant window sizes; verify confirmation and restore interactions.
