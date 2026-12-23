# Changelog

Changes in the latest Commit+ release compared with the previous release.

## v1.1.33

Changes since `v1.1.32`.

### Added

- **Review Changes** (Pro) — Open **Repository → Review Changes…**, or the checklist button in File Status, to go through a large set of changes hunk by hunk. Accept stages a change, Reject removes it from your files, and both can be undone. Reviewed marks stay until the change itself changes. From the Worktree Dashboard, **Review…** shows a whole branch against its base, read-only.
- **Risk highlights** — Review Changes flags deleted or skipped tests, build and CI configuration, lockfiles, entitlements, possible secrets, very large hunks, public API changes and files outside the area you expect, and explains each flag. You can edit the rules.
- **Split into Commits** — Turn one large change into several commits, down to single hunks, without changing the files on disk. If a commit fails, your branch and staged changes go back to how they were. The whole split can be undone.
- **AI help while reviewing** — Explain a hunk or file, summarize the change with points to double-check, suggest commits and write their messages with the provider you already use. Changes that look like they contain secrets are not sent.
- **AI-assisted commits in history** — Commits with a known marker, such as a co-author trailer from Claude, Codex, Copilot or Cursor, get a badge in History, commit details and Blame. Filter History to AI-assisted commits or commits without a marker, and edit the detection rules in **Settings → AI**. Commit+ can also add a trailer to commit messages it generates; this is off by default. Available on every plan.

### Fixed

- **Stage Hunk could stage the wrong place** — In a file with repeated code, staging a hunk below other unstaged hunks could change an identical block elsewhere in the staged version, without an error. Stage, Unstage and Discard now always use the hunk you see.
- **Stage Selected Lines failed with “corrupt patch”** — This happened in the last hunk of a file, and when only some of a hunk’s changes were selected.
- **Lines that look like conflict markers** — Staging, unstaging or discarding a hunk with a line such as a `=======` heading underline now works.

[Compare v1.1.32 to v1.1.33](https://github.com/Commit-Plus/commit-plus/compare/v1.1.32...v1.1.33)
