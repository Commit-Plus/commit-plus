# Tasks

## 1. Polar sandbox

- [x] 1.1 Create the one-time Pro Lifetime product (USD and VND) with a license-key benefit, activation limit 3, no expiry; verify a test checkout issues a key
- [ ] 1.2 Verify activate, validate, deactivate, the limit error, and refund revocation with test requests, and whether the customer portal can remove activations; record the response fields in design.md

## 2. License client and state

- [x] 2.1 Add `PolarLicenseClient` and Info.plist organization/benefit IDs per configuration; verify with `LicenseClientTests` (stubbed URLSession: success, limit, revoked, wrong benefit, network error)
- [x] 2.2 Add the Keychain license store; verify with `LicenseStoreTests` through the protocol seam, including that nothing is written to UserDefaults
- [x] 2.3 Add `LicenseController` (activation, daily revalidation, 30-day grace, clock rollback, deactivation); verify with `LicenseControllerTests` using an injected clock

## 3. Feature access

- [x] 3.1 Add `featureEntitlement` and the `.license` source; verify with `LicenseProAccessTests` that every `PlanFeature` follows the Pro rule while sync and Commit+ AI stay off
- [x] 3.2 Move feature-gate call sites to `featureEntitlement`, including the `.free` substitution in `macgitApp` and LFS access identity; verify by searching for remaining `.entitlement` reads and justifying each as cloud or account display
- [x] 3.3 Reorder sign-in checks so licensed users are not asked to sign in (AI commit gate, repository chat, Repository AI view, LFS, pull request and account prompts); verify with `LicenseProAccessTests` and existing gate tests
- [x] 3.4 Let Jira connect and persist without an account; verify with `JiraConnectionControllerTests` (licensed signed out, then signed in)

## 4. UI

- [x] 4.1 Add the License section in Settings (entry, masked key, status, deactivate, excluded-services note); verify it works signed out
- [ ] 4.2 Add "Buy Lifetime" and "Enter License Key" to the upgrade and login-required sheets and update their copy; verify activation from a sheet unlocks the feature in that window
- [ ] 4.3 Show license status where plan is displayed (account menu, profile) and the not-included text for sync and Commit+ AI; verify for signed-out, Free, and Pro accounts
- [ ] 4.4 Manually review Settings and both sheets at small and large window sizes in light and dark mode

## 5. Website (`../landing-page`)

- [ ] 5.1 Add the lifetime price to the pricing API and page with account-free checkout and a clear list of exclusions; verify with `pnpm build` and a sandbox purchase
- [ ] 5.2 Handle the success page for an account-free order (where to find the key); verify after a sandbox purchase
- [ ] 5.3 Restrict promotion codes to subscription products; verify the lifetime checkout shows the full price
- [ ] 5.4 Update terms, refund, privacy, and FAQ text (lifetime definition, 3 Macs, data sent to Polar); verify by reading the rendered pages
- [x] 5.5 Confirm a lifetime order leaves Firestore account entitlement unchanged for a matching email; verify by source review and a unit test of the product filter

## 6. Validation and rollout

- [x] 6.1 Run `LicenseClientTests`, `LicenseStoreTests`, `LicenseControllerTests`, `LicenseProAccessTests`, `JiraConnectionControllerTests`, and `FeatureAccessPolicyTests`, `FeatureAccessControllerTests`, `FeatureAccessNoticeTests`, then `git diff --check`
- [ ] 6.2 Sandbox end to end in the app: buy, activate on two installs, hit the limit, deactivate, refund, confirm access ends
- [ ] 6.3 With explicit user authorization, create the production Polar product and benefit and set the production IDs; verify with one real activation
- [ ] 6.4 With explicit user authorization, publish the website changes after the app release is available; verify the live checkout
