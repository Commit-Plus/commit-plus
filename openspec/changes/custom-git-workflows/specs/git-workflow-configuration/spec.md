# Spec Delta

## Purpose

Lets users describe the branch model a repository follows, so that Commit+ can start, label, and finish branches according to that model instead of one fixed git-flow layout.

## ADDED Requirements

### Requirement: Base branches are configurable
The system SHALL let users define an ordered list of 1 to 10 base branches for a repository and add, rename, reorder, and remove entries. Topic types that use a base branch SHALL keep using it when its entry is renamed.

#### Scenario: Single base branch
- **WHEN** a user configures `main` as the only base branch and saves
- **THEN** the workflow is accepted and no Develop branch is required

#### Scenario: Rename a base branch entry
- **WHEN** a user changes the base branch entry `develop` to `next`
- **THEN** every topic type that started from or finished into `develop` now uses `next`

#### Scenario: Remove a base branch in use
- **WHEN** a user tries to remove a base branch that a topic type starts from or finishes into
- **THEN** the removal is refused and the topic types that use it are named

### Requirement: Topic types are configurable
The system SHALL let users define an ordered list of 1 to 12 topic types and add, edit, reorder, and remove them. Each type SHALL have a name, a branch prefix, a color, a start branch, 1 to 5 ordered finish targets, a finish strategy, and an option to create a tag on finish.

#### Scenario: Add a custom topic type
- **WHEN** a user adds a type named "Docs" with prefix `docs/` that starts from and finishes into `main`
- **THEN** Start Docs and Finish Docs become available for that repository

#### Scenario: Remove a topic type
- **WHEN** a user removes a topic type and saves
- **THEN** its Start and Finish commands disappear and existing branches with that prefix are left unchanged

### Requirement: Invalid workflows cannot be saved
The system SHALL refuse to save an enabled workflow that is invalid and SHALL state the problem in the settings.

#### Scenario: Conflicting names
- **WHEN** two base branches or two topic types have the same name
- **THEN** saving is refused with a message naming the duplicate

#### Scenario: Conflicting prefixes
- **WHEN** a prefix is empty, duplicated, or is the beginning of another type's prefix
- **THEN** saving is refused with a message about the prefixes

#### Scenario: Missing or invalid branch
- **WHEN** a base branch does not exist locally, or a prefix cannot form a valid Git branch name
- **THEN** saving is refused with a message naming the branch or topic type

#### Scenario: Strategy does not support several targets
- **WHEN** a topic type with more than one finish target uses squash or rebase
- **THEN** saving is refused with a message that only merge commits support several targets

### Requirement: Missing base branches can be created
The system SHALL offer to create a configured base branch that does not exist locally, starting from another base branch that does exist, without changing the current branch.

#### Scenario: Create a missing Develop branch
- **WHEN** a workflow uses `develop`, only `main` exists, and the user chooses to create it
- **THEN** `develop` is created from `main` and the current branch stays checked out

#### Scenario: Nothing to start from
- **WHEN** none of the configured base branches exist locally
- **THEN** creation is not offered and the user is asked to select an existing branch

### Requirement: Workflow templates
The system SHALL offer git-flow, GitHub Flow, and GitLab Flow templates. Applying one SHALL replace the draft's base branches and topic types, keep other workflow preferences, and take effect only when the user saves.

#### Scenario: Apply git-flow
- **WHEN** a user applies the git-flow template
- **THEN** the draft has Main and Develop, with Feature and Bugfix from Develop into Develop, Release from Develop into Main then Develop, and Hotfix from Main into Main then Develop, with tags on Release and Hotfix

#### Scenario: Apply GitHub Flow
- **WHEN** a user applies the GitHub Flow template
- **THEN** the draft has only the main branch, with Feature and Bugfix that start from it and squash into it

#### Scenario: Apply GitLab Flow
- **WHEN** a user applies the GitLab Flow template
- **THEN** the draft has the main branch and Production, with Feature and Bugfix that start from and merge into the main branch

#### Scenario: Cancel after applying a template
- **WHEN** a user applies a template and closes the settings without saving
- **THEN** the saved workflow is unchanged

### Requirement: Suggested template for new setups
When a repository has no workflow yet, the system SHALL preselect a template from its local branches and SHALL leave the workflow disabled until the user enables and saves it.

#### Scenario: Develop branch exists
- **WHEN** a repository without a workflow has a `develop` branch
- **THEN** the git-flow template is preselected

#### Scenario: Production branch exists
- **WHEN** a repository without a workflow has `production` and no `develop`
- **THEN** the GitLab Flow template is preselected

#### Scenario: Only a main branch exists
- **WHEN** a repository without a workflow has `master` and neither `develop` nor `production`
- **THEN** the GitHub Flow template is preselected with `master` as the base branch

### Requirement: Older configurations keep working
The system SHALL read configurations saved by earlier versions and convert them to an equivalent workflow with the same branches, prefixes, start points, finish targets, strategies, tag options, and preferences. Reading alone SHALL NOT rewrite the stored file.

#### Scenario: Open a repository configured earlier
- **WHEN** a repository has a saved configuration with custom prefixes and rebase for Feature and Bugfix
- **THEN** Start and Finish behave as they did before the update without any user action

#### Scenario: Configuration from a newer app
- **WHEN** the stored configuration has a version this app does not support
- **THEN** the workflow is reported as unsupported and the file is not changed

### Requirement: Branch labels follow the workflow
The system SHALL label topic branches in the sidebar with the name and color of their type, and base branches as Main, Develop, or Production for entries kept from a template and Base otherwise. Labels SHALL respect the full, initial, and hidden display modes. An exact base branch match SHALL take precedence over a prefix match.

#### Scenario: Custom type label
- **WHEN** the workflow has a type "Docs" with prefix `docs/` and the display mode is full
- **THEN** branch `docs/readme` shows a "Docs" label in the configured color

#### Scenario: Base branch that matches a prefix
- **WHEN** `release/stable` is a base branch and Release uses prefix `release/`
- **THEN** `release/stable` is labeled as a base branch and Finish Release is not offered on it
