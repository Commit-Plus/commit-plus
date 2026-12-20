# Changelog

Changes in the latest Commit+ release compared with the previous release.

## v1.1.31

Changes since `v1.1.30`.

### Added

- **Checkpoints for coding agents** — Commit+ automatically snapshots your working tree, including staged changes and new files, whenever files change outside the app, for example while Claude Code, Codex or Cursor edits your code. Open **Repository → Show Checkpoints** to see what changed at each point and restore one file or the whole working tree, then undo the restore if needed. Create a named checkpoint before a big task with **Repository → Create Checkpoint…** (`Cmd+Shift+K`). Checkpoints never move `HEAD`, create commits or get pushed. They are free in every repository; automatic checkpoints are kept for 6 hours on Free and 3 days on Pro, and named ones until you delete them.
- **HTTPS certificate verification per remote** — Repository Settings → Advanced shows whether Git verifies the HTTPS certificate of each remote's fetch and push server. You can turn verification off for one server in one repository, for example a self-hosted server with a self-signed certificate, after a warning, and turn it back on at any time.

### Improved

- **Works alongside agents and other Git tools** — Commit+ no longer locks the Git index while it refreshes status in the background, so agents, editors and terminal commands no longer fail with `index.lock` errors while Commit+ is open.
- **Fewer keychain password prompts** — Saved tokens, API keys and license keys move to the app's own keychain the first time they are read, so updates no longer ask for your keychain password once per item.
- **Faster filtering** — Filtering the repository list, Git LFS files, branch comparison files and the reflog waits until you pause typing, so long lists stay responsive.

### Fixed

- **System appearance** — Switching the appearance back to System now updates every open window immediately.
- **Background activity log** — The Audit list in background activity records Git actions again when more than one copy of Commit+ has been open.

[Compare v1.1.30 to v1.1.31](https://github.com/Commit-Plus/commit-plus/compare/v1.1.30...v1.1.31)
