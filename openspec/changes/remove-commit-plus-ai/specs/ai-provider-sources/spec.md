## ADDED Requirements

### Requirement: AI runs on the user's own providers
Commit+ SHALL offer only on-device providers, providers using the user's own API key, and providers using the user's own connected account. It MUST NOT offer a provider whose usage Commit+ pays for.

#### Scenario: Provider list
- **WHEN** a user opens the AI provider list
- **THEN** no Commit+ AI provider is listed

#### Scenario: Previously selected Commit+ AI
- **WHEN** a user whose saved provider is Commit+ AI opens the updated app
- **THEN** Apple Intelligence is selected

#### Scenario: Commit message generation
- **WHEN** a signed-out or Free user generates a commit message with an available provider
- **THEN** generation starts without a plan prompt
