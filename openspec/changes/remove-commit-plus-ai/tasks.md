# Tasks

## 1. App

- [x] 1.1 Remove the provider, client, usage UI, tests, and `COMMIT_PLUS_AI_BASE_URL`; verify by searching for references and running `macgitTests`
- [x] 1.2 Remove the commit-message access gate and update license copy; verify with the existing gate tests
- [ ] 1.3 Review AI settings, the provider menu, and commit-message generation in the running app

## 2. Website (`../landing-page`)

- [ ] 2.1 Decide the subscription offer without Commit+ AI
- [ ] 2.2 Update pricing, FAQ, terms, privacy, and blog copy; verify with `pnpm build`
- [ ] 2.3 Notify active subscribers

## 3. Service shutdown (after a released app without the provider)

- [ ] 3.1 Stop accepting requests, then remove the service and its scheduled jobs in `../landing-page`, with explicit authorization
  - The deployed service and scheduled jobs were removed on 2026-12-12 at the owner's request, ahead of the app release. The source is still in `../landing-page`.
- [ ] 3.2 Revoke the provider key and remove obsolete data per the privacy policy
- [ ] 3.3 Archive this change and retire the local-only managed-inference spec
