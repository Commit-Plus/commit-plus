# Spec Delta

## Purpose

Keeps a repository's workflow configuration consistent across a user's devices without exposing machine-specific preferences or letting older app versions damage it.

## ADDED Requirements

### Requirement: Workflow syncs per repository
When Commit+ Cloud sync is available and turned on, the system SHALL sync the base branches, topic types, enabled state, and label display mode of each repository with a recognized remote. A local edit that has not been uploaded SHALL win over the cloud copy.

#### Scenario: New clone on another Mac
- **WHEN** a user opens a clone without a workflow and a synced workflow exists
- **THEN** the synced workflow is applied

#### Scenario: Edit while sync is off
- **WHEN** a signed-in user edits the workflow with sync off and later turns sync on
- **THEN** the local edit is uploaded and not replaced by the cloud copy

#### Scenario: Sync fails
- **WHEN** an upload fails
- **THEN** the workflow is saved locally, keeps working, and is uploaded on a later sync

### Requirement: Machine-specific preferences stay local
The system SHALL NOT upload the default start destination, local cleanup preferences, repository paths, or pending finish state.

#### Scenario: Apply a synced workflow
- **WHEN** a synced workflow is applied on a Mac that starts topics in new worktrees by default
- **THEN** that default stays unchanged

### Requirement: Older app versions are isolated
The system SHALL store the new workflow separately from the copy used by earlier versions and SHALL NOT modify that older copy.

#### Scenario: Older app saves its configuration
- **WHEN** an older version saves Git Flow settings for the same repository
- **THEN** the new workflow is unchanged and the older version shows no sync error

### Requirement: Import of the older cloud copy
When no new cloud workflow exists, the system SHALL import the older cloud copy once and upload it in the new form, unless this Mac already has a workflow saved in the new form, which SHALL be uploaded instead.

#### Scenario: First sync after updating
- **WHEN** only the older cloud copy exists and the local configuration predates the update
- **THEN** the older copy is converted, applied, and uploaded in the new form

#### Scenario: Custom workflow already saved locally
- **WHEN** only the older cloud copy exists and this Mac has a saved custom workflow
- **THEN** the custom workflow is kept and uploaded

### Requirement: Unusable cloud workflows are not applied
The system SHALL NOT apply or overwrite a cloud workflow with an unsupported newer version, and SHALL NOT apply one that is malformed or invalid. The local workflow SHALL keep working and a sync warning SHALL be shown.

#### Scenario: Newer cloud version
- **WHEN** the cloud workflow was saved by a newer app with an unsupported format
- **THEN** the local workflow keeps working, the cloud copy is not changed, and the user is told to update

#### Scenario: Malformed cloud workflow
- **WHEN** a cloud topic type refers to a base branch that is not in the workflow
- **THEN** the local workflow is unchanged and a sync warning is shown
