## Context

`Commit` holds only the subject, and History loads pages with `git log`. Markers live in the message body.

## Decisions

- **One matcher, two engines.** A rule is a name plus line patterns. A pattern is plain text, case-insensitive, matched anywhere within one message line, with `*` matching any run of characters. It is translated to a POSIX ERE for `git log -E -i --grep` and to an equivalent `NSRegularExpression` in Swift to name the matching rule. Users never write regular expressions, so an invalid pattern cannot break History.
- **Annotate after loading.** Pages keep their current log format. After a page is published, `GitStatusService.aiProvenance(for:rules:in:)` runs `git log --no-walk --no-notes -E -i --grep… --format=%H%x00%B` over the loaded hashes in chunks; only marked commits produce output. The badge therefore never delays or fails the list.
- **Filter in Git.** The History filter adds the same `--grep` arguments (plus `--invert-grep` for unmarked) to every log used for a page, so paging and search stay correct.
- **Match identities, not first names.** Default co-author patterns use agent e-mail addresses. A person named Claude is not flagged.
- **Wording.** The absence of a marker does not prove human authorship, so the filter says "No AI marker", not "Human".
- **Storage.** Rules and the trailer setting live in `UserDefaults` on this Mac. `CloudSettingsDocument` is unchanged.
- **Trailer.** `AIProviderController.generateCommitMessage` is the single point all generated messages pass through, so the trailer is added there: `Assisted-by: Commit+ AI (<provider>)`. It is part of the editable draft.

## Risks

- Squash and rebase tools may drop trailers → documented limit; the badge says a marker was found, nothing more.
- Many rules make long argument lists → rules and patterns are few; hashes are chunked.
