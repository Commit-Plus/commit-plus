# Changelog

Changes in the latest Commit+ release compared with the previous release.

## v1.1.32

Changes since `v1.1.31`.

### Added

- **Agents over MCP** — Commit+ includes a Model Context Protocol server, so Claude Code, Codex, Cursor, Visual Studio Code, GitHub Copilot CLI, Gemini CLI, Antigravity and OpenCode can read status, diffs and history, create checkpoints, and commit, restore and undo through Commit+ with its safety checks, undo and attribution. Connect a client from **Settings → MCP → Connect a Client…**. Available on every plan.
- **Worktree Dashboard** (Pro) — Open **Repository → Worktree Dashboard** to see every worktree of a repository side by side: base branch, ahead/behind, uncommitted files, line counts, recent activity and the last agent session. Files changed in more than one worktree are flagged, and **Preview Conflicts** checks two worktrees without touching them. Merge, rebase, squash or cherry-pick a worktree into its base, or discard it, with undo; a discarded worktree is kept for 14 days.
- **Checkpoints after external Git commands** — When a Git command run outside Commit+, such as `reset --hard` or `checkout`, replaces files in your working tree, Commit+ captures a checkpoint labeled with that command, so you can get your previous files back.

### Improved

- **Compare checkpoints** — In the Checkpoints window, compare a checkpoint with the working tree, the previous checkpoint or any other checkpoint.
- **Checkpoint header button** — Show **Create Checkpoint** in the repository header from **Settings → Appearance**, to save the working tree before an agent run.

[Compare v1.1.31 to v1.1.32](https://github.com/Commit-Plus/commit-plus/compare/v1.1.31...v1.1.32)
