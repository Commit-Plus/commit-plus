# Spec Delta

## Purpose

Lets a buyer turn a lifetime license key into Pro access on a Mac without a Commit+ account, and keep control of which Macs use it.

## ADDED Requirements

### Requirement: Activate a license key
Commit+ SHALL let a user enter a license key and activate it on this Mac without signing in. Pro access SHALL be granted only after Polar confirms the key is granted and belongs to the Commit+ Pro Lifetime benefit.

#### Scenario: Successful activation
- **WHEN** a signed-out user submits a valid key with a free activation slot
- **THEN** this Mac is shown as licensed and Pro features are available immediately

#### Scenario: Activation limit reached
- **WHEN** the key is already active on 3 Macs
- **THEN** activation fails with a message saying the limit is reached and how to free a slot

#### Scenario: Unknown, revoked, or other-product key
- **WHEN** the key does not exist, is revoked or disabled, or belongs to a different product
- **THEN** no Pro access is granted and the reason is shown without exposing the key in logs

#### Scenario: Offline activation
- **WHEN** Polar cannot be reached during activation
- **THEN** activation fails with a retryable network message

### Requirement: Store license data securely
The license key and activation identifier SHALL be stored only in this Mac's Keychain. They MUST NOT be written to UserDefaults, synced settings, logs, diagnostics, or AI context. The activation label sent to Polar MUST NOT contain the user's name or computer name.

#### Scenario: Inspect the license
- **WHEN** a licensed user opens the license settings
- **THEN** only a masked key is displayed

### Requirement: Periodic revalidation
Commit+ SHALL revalidate an active license in the background at most once per day. Network and server errors MUST NOT remove access until 30 days have passed since the last successful validation.

#### Scenario: Offline within the grace period
- **WHEN** the Mac has been offline for less than 30 days since the last successful validation
- **THEN** Pro access continues without interruption

#### Scenario: Grace period expired
- **WHEN** 30 days pass without a successful validation
- **THEN** Pro access is suspended, the stored key is kept, and the user is asked to connect to verify it

#### Scenario: Verification restored
- **WHEN** a suspended license validates successfully
- **THEN** Pro access returns without re-entering the key

#### Scenario: Revoked or removed
- **WHEN** Polar answers that the key is revoked, disabled, or no longer activated on this Mac
- **THEN** Pro access from the license ends and the user is told why

#### Scenario: Clock moved backwards
- **WHEN** the system clock is more than one day earlier than the last successful validation
- **THEN** the grace period is not extended and validation is required

### Requirement: Deactivate this Mac
Commit+ SHALL let a user deactivate the license on this Mac, freeing one activation slot. Local license data SHALL be removed only after Polar confirms the deactivation. When Polar reports that it cannot find the key or activation, the app SHALL keep the activation ID, show the license as no longer valid, and remove it only when the user chooses to.

#### Scenario: Successful deactivation
- **WHEN** the user confirms deactivation while online
- **THEN** the key is removed from this Mac and Pro access from the license ends

#### Scenario: Deactivation after the key was rotated
- **WHEN** the user deactivates while the stored key has been replaced in Polar's portal
- **THEN** the activation ID stays on this Mac, so entering the new key reuses the activation

#### Scenario: Offline deactivation
- **WHEN** Polar cannot be reached
- **THEN** the license stays active on this Mac and the user is asked to retry

### Requirement: Manage the license in Polar's customer portal

The app SHALL link to Polar's customer portal, where the buyer can view or rotate the license key and remove activated Macs.

#### Scenario: Open the portal

- **WHEN** the user chooses to manage the license from license settings or key entry
- **THEN** the customer portal for the configured environment opens in the browser

#### Scenario: Enter a rotated key

- **WHEN** this Mac has an activation and the user enters the key that replaced its stored key
- **THEN** the app keeps the existing activation and stores the new key
