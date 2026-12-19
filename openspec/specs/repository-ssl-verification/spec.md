# repository-ssl-verification Specification

## Purpose
Lets users safely manage a narrowly scoped certificate verification exception for HTTPS remotes in a single repository.

## Requirements

### Requirement: Scope exceptions to one HTTPS remote origin
The application SHALL leave certificate verification enabled by default and store any exception only in the current repository's URL-scoped Git configuration.

#### Scenario: HTTPS exception is enabled
- **WHEN** the user confirms disabling verification for a selected HTTPS remote
- **THEN** the application stores `http.<scheme://host[:port]/>.sslVerify=false` in that repository's local configuration and displays the covered origin

#### Scenario: Another remote uses a different host
- **WHEN** an exception is enabled for one HTTPS remote host
- **THEN** the configuration for another host is unaffected

#### Scenario: Remote URL contains credentials or a path
- **WHEN** an HTTPS remote includes user information, percent-encoded characters, or a trailing path
- **THEN** the configuration scope uses only the normalized scheme and host with optional port, without user information

### Requirement: Confirm and restore verification exceptions
The application SHALL explain the man-in-the-middle risk and require explicit confirmation before enabling an exception, and SHALL remove only that exact local URL-scoped entry when verification is restored.

#### Scenario: User enables an exception
- **WHEN** the user chooses to disable verification
- **THEN** the application presents a security warning and writes nothing unless the user confirms

#### Scenario: User restores verification
- **WHEN** the user chooses Restore verification
- **THEN** the application unsets only the selected origin's repository-local key and leaves inherited settings untouched

### Requirement: Show inherited SSL verification settings read-only
The application SHALL show applicable global, system, and other inherited SSL verification values with their origins and scopes without modifying them.

#### Scenario: Inherited configuration exists
- **WHEN** inherited SSL verification entries are present
- **THEN** the settings view displays their scope, origin, and value read-only

### Requirement: Restrict the control to HTTPS remotes
The application SHALL hide or disable the exception for SSH and non-HTTPS remote URLs with a short explanation.

#### Scenario: Remote uses SSH or another scheme
- **WHEN** the selected remote is not HTTPS
- **THEN** the exception cannot be enabled and the view explains that HTTPS is required
