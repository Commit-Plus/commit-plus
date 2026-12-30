<p align="center">
  <img src=".github/assets/logo.png" width="128" height="128" alt="Commit+">
</p>

<p align="center">
  <h1 align="center">Commit+</h1>
</p>

<p align="center">
  The Git client for the age of coding agents.<br>
  Native on macOS. Free and open source.
</p>

<p align="center">
  <a href="https://github.com/Commit-Plus/commit-plus/releases/latest"><img src="https://img.shields.io/github/v/release/Commit-Plus/commit-plus?label=release" alt="Latest release"></a>
  <a href="https://github.com/Commit-Plus/commit-plus/releases/latest"><img src="https://img.shields.io/badge/Swift-5.0-orange" alt="Swift"></a>
  <a href="https://img.shields.io/badge/macOS-26.2%2B-blue"><img src="https://img.shields.io/badge/macOS-26.2%2B-blue" alt="macOS"></a>
  <a href="https://www.gnu.org/licenses/agpl-3.0"><img src="https://img.shields.io/badge/License-AGPL_v3-blue.svg" alt="License: AGPL v3"></a>
</p>

<p align="center">
  <a href="https://commitplus.app/" target="_blank">Website</a> •
  <a href="https://x.com/commitplus" target="_blank">X</a> •
  <a href="https://github.com/Commit-Plus/commit-plus/releases/latest" target="_blank">Download</a> •
  <a href="https://docs.commitplus.app/" target="_blank">Documentation</a> •
  <a href="https://commitplus.app/sponsors" target="_blank">Sponsor</a>
</p>

---

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/dark-commit-plus.png">
    <source media="(prefers-color-scheme: light)" srcset=".github/assets/commit-plus.png">
    <img alt="Commit+, an agent-driven Git client for macOS" src=".github/assets/commit-plus.png" width="800">
  </picture>
</p>

Coding agents such as Claude Code, Codex, and Cursor now write a large share of the code in many repositories. They are fast, but they also rewrite dozens of files at once, work in parallel branches, and leave you with diffs too large to read line by line.

Commit+ does not try to be another coding agent. It is the place where you **supervise, review, and safely land** the work your agents produce: every change they make is recoverable, every diff is easy to inspect, and every risky Git operation goes through checks and undo. Under the hood it is a fast, complete Git client built with Swift and SwiftUI, deeply integrated with macOS.

## Built for agent-driven development

### Available now

- **Checkpoints and rewind**: While a repository is open, Commit+ automatically snapshots your working tree as files change, including untracked files and staged changes. Browse the timeline, see what an agent changed and when, and restore everything or only the files you pick. Every restore is protected by a safety checkpoint and can be undone. Checkpoints never touch branches, history, or remotes. Create a named one with `Shift+Cmd+K` before a big agent run. See [Checkpoints](https://docs.commitplus.app/features/checkpoints).
- **Undo for Git actions**: Undo and redo commits, stashes, discards, branch operations, history rewrites, and supported remote actions, with precondition checks before anything destructive runs.
- **Worktrees for parallel agents**: Create, label, move, lock, and remove worktrees from the sidebar, each with its own independent checkpoint timeline. Workflow topics can start directly in a new worktree.
- **Repository AI with guardrails**: Ask questions about your repository and let the assistant run Git actions only through typed tools, policies, and your confirmation. Bring your own key (OpenAI, Gemini, Claude, DeepSeek, OpenRouter), use Apple Intelligence, or use a local Claude Code or Codex CLI.
- **Agent-friendly by design**: Background reads never take Git's index lock, so agents and terminals keep running Git commands while Commit+ is open. The `commit` CLI opens any repository or worktree from Terminal.

### Coming soon

These are planned and tracked in the [roadmap](https://github.com/Commit-Plus/commit-plus/issues/99). Feedback is welcome on each issue.

- **Worktree dashboard** ([#95](https://github.com/Commit-Plus/commit-plus/issues/95)): see which agents are active, how far each worktree has diverged, how big each diff is, and whether two agents' work will conflict before you land it.
- **Review mode for large diffs** ([#96](https://github.com/Commit-Plus/commit-plus/issues/96)): risk highlights for deleted tests, CI, config, and secrets; per-hunk accept and reject; and splitting one huge agent change into reviewable commits.
- **Agent integration through MCP and the `commit` CLI** ([#97](https://github.com/Commit-Plus/commit-plus/issues/97)): let agents create checkpoints, commit with your rules, and undo through Commit+'s safety layer, with every action visible in the app.
- **AI provenance** ([#98](https://github.com/Commit-Plus/commit-plus/issues/98)): show which commits were AI-assisted in History, commit details, and blame, with filters.

## Installation

Install with [Homebrew](https://brew.sh):

```bash
brew tap commit-plus/tap
brew trust --tap commit-plus/tap
brew install --cask commit-plus
```

`brew trust` is required by recent Homebrew versions for third-party taps; skip it on older versions that do not have the command.

Or download the signed and notarized `.dmg` from the [latest release](https://github.com/Commit-Plus/commit-plus/releases/latest). Commit+ updates itself in the app either way.

## A complete Git client

Everything you expect from a Git client is still here, built natively for macOS.

### Revision Browser & Visual Comparisons

- **Browse any revision**: Explore its complete file and folder tree without checking it out, with text, image, and Git LFS previews.
- **Compare files and folders**: Compare a path in your working tree or a revision against any commit, branch, or tag.
- **Compare branches**: Inspect changed files, unique commits, merge bases, and ahead/behind counts using merge-base or tip-to-tip comparisons.

### Selective Apply & Revert

Bring back only the changes you need from any commit — or reverse them — by file, hunk, or selected lines. Commit+ previews the patch, detects stale state, and provides visual conflict resolution when changes do not apply cleanly.

### Git LFS

Set up Git LFS, manage tracking rules, find and convert large files, inspect local object availability, and download missing content with progress and cancellation. Commit+ can use System Git LFS or manage its own private runtime, including LFS-aware clone and revision previews.

### Drag & Drop Workflows

Stage and unstage files, apply stashes, reorder or squash commits, cherry-pick or revert across branches, merge or rebase branches, and publish or pull branches with direct manipulation.

### Safe, Complete Git Management

- **Everyday Git**: Commit, fetch, pull, push, branch, merge, rebase, stash, cherry-pick, revert, reset, tags, and reflog.
- **Interactive rebase**: Right-click a History commit to reorder or rewrite a linear commit range. Eligible commits on the current branch offer Reword Message, Edit, Squash into Parent, Fixup into Parent, and Drop, including published commits. Squash and fixup also support a merge commit as the immediate parent. Continue, skip, or abort a paused rebase from File Status. Rewriting published history may require a force push. Other ranges containing merge commits are not supported.
- **Undo & redo**: Recover from staging, commits, stashes, discards, branch operations, and supported remote actions.
- **Conflict resolution**: Review inline conflicts, choose resolutions, stage the result, or continue/skip/abort interrupted operations.
- **Worktrees & submodules**: Create and manage worktrees, plus add, initialize, update, synchronize, edit, and remove submodules from the sidebar.
- **Pull requests**: Create pull requests for GitHub, GitLab, and Bitbucket repositories, with in-app review for GitHub and GitLab.

### Workflows

Start from git-flow, GitHub Flow, or GitLab Flow, or define your own base branches and topic types, each with its own prefix, start branch, finish targets, strategy, and tag option. No external `git-flow` installation is needed. Start topics in the current repository or a new worktree, finish with a merge commit, squash, or rebase, and recover interrupted finishes.

### AI-Assisted Git

Generate editable Conventional Commit messages with Apple Intelligence or your own OpenAI, Gemini, Claude, DeepSeek, or OpenRouter key. Repository AI can inspect repository context and route supported actions through Commit+'s existing safety and confirmation flows.

### Search & Terminal Integration

Quick Search finds commits, files, branches, and tags from one place. The optional `commit` CLI opens a repository in Commit+ from Terminal:

```sh
commit                  # Open the current folder's repository
commit .                # Same behavior
commit "/path/to/repo"   # Open a specific repository
commit --help
```

Install it from **Settings → General → Command Line**. The command opens the repository; it does not create a Git commit. Subfolders and linked worktrees are supported.

## System Requirements

- **macOS**: 26.2+
- **Xcode**: 26.2+ (to build from source)
- **Git**: Installed on the system (Homebrew or Xcode Command Line Tools)

## Sponsors

Commit+ is free, open source and built by one independent developer. If it is useful to you, you can support its development on [GitHub Sponsors](https://github.com/sponsors/Tranthanh98) or [Ko-fi](https://ko-fi.com/thanhtran2412). Sponsors can have their name or logo listed here and on the website. See the [sponsors page](https://commitplus.app/sponsors) for details.

## Contributing

We welcome contributions! Please see [CONTRIBUTING.md](CONTRIBUTING.md) for setup instructions, coding conventions, and pull request guidelines, and follow our [Code of Conduct](CODE_OF_CONDUCT.md).

For security issues, please refer to [SECURITY.md](SECURITY.md).

## License

This project is licensed under the [GNU Affero General Public License v3.0 (AGPLv3)](LICENSE).

For GitHub Enterprise Server and GitLab Self-Managed setup, see [Self-hosted Git providers](docs/self-hosted-git-providers.md).
