# Spec Delta

## Purpose

Defines what a licensed Mac can use, how a license combines with a Commit+ account, and how the lifetime purchase is offered.

## ADDED Requirements

### Requirement: License grants local Pro features
An active license SHALL give the same feature access as the Pro plan under the current feature policy, including repository-scope rules and global kill switches. When the policy is unavailable, the local fallback policy SHALL decide.

#### Scenario: Private repository while signed out
- **WHEN** a signed-out licensed user uses a Pro feature on a private repository
- **THEN** it runs without a sign-in or upgrade prompt

#### Scenario: Bring-your-own-key AI
- **WHEN** a signed-out licensed user configures an AI provider with their own key or account
- **THEN** commit messages, repository chat, Repository AI workflows, and conflict resolution work with that provider, keeping existing confirmation steps

#### Scenario: Feature disabled by policy
- **WHEN** the feature policy disables a feature globally
- **THEN** a license does not override it

#### Scenario: Jira without an account
- **WHEN** a signed-out licensed user connects a Jira site
- **THEN** the connection is saved on this Mac and Jira Issues works

### Requirement: License excludes Commit+ cloud services
A license MUST NOT grant Commit+ Cloud sync or the Commit+ AI provider and its quota. Those SHALL require a signed-in account with an active Pro subscription.

#### Scenario: Licensed user looks at sync
- **WHEN** a licensed user without a Pro subscription opens sync settings
- **THEN** sync stays off and the app states that the lifetime license does not include it

#### Scenario: Licensed user looks at Commit+ AI
- **WHEN** a licensed user without a Pro subscription opens the AI provider list
- **THEN** Commit+ AI is unavailable and other providers are usable

### Requirement: License and account are independent
Pro features SHALL be available when either a Pro subscription or an active license grants them. Signing in or out MUST NOT activate, deactivate, or delete the license.

#### Scenario: Free account on a licensed Mac
- **WHEN** a licensed user signs in with a Free account
- **THEN** local Pro features remain available and cloud services stay unavailable

#### Scenario: Subscriber with a license
- **WHEN** a Pro subscriber also has an active license
- **THEN** cloud services follow the subscription

#### Scenario: License removed
- **WHEN** the license is deactivated and there is no Pro subscription
- **THEN** Pro features are gated as for a Free user, and local data such as saved provider connections is not deleted

### Requirement: Lifetime option in upgrade prompts
Where Commit+ prompts an unlicensed, non-Pro user to upgrade or to sign in for a Pro feature, it SHALL also offer buying the lifetime license and entering a key, neither of which requires sign-in. The prompt MUST state that the license excludes cloud sync and Commit+ AI. Prompts for Commit+ AI itself MUST NOT offer the license.

#### Scenario: Signed-out user hits a Pro gate
- **WHEN** a signed-out user tries a Pro-only feature
- **THEN** they can sign in, buy the lifetime license, or enter a key

#### Scenario: Commit+ AI prompt
- **WHEN** a signed-out user requests a commit message from Commit+ AI
- **THEN** the prompt asks for sign-in only, and on a licensed Mac says the license does not include Commit+ AI

#### Scenario: Activation from a prompt
- **WHEN** activation succeeds from an upgrade prompt
- **THEN** the prompt closes and the feature becomes available in that window
