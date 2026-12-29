# App (iOS)

<!-- keel:begin ios -->
Swift 6 / SwiftUI iOS client (iOS 17+), built as **layered SwiftPM packages under mandatory TDD**: it renders
offline-first from a local GRDB store, talks to the server through one `Client` per API and the
`{data, errors, traceId}` envelope, and signs in with OIDC + PKCE (AppAuth) once `iam` is wired.
Root `CLAUDE.md` owns the invariants, workflow, Definition of Done and shared principles; this file adds the app.

## Rules — loaded as skills

The `keel-ios` skills load automatically when working on files in `app/`. Tasks touching `app/` are
dispatched to the `keel-ios:implementer` agent.

| Need | Skill |
|------|-------|
| Principles applied to the app, layering, package graph, naming, suffixes, injection, composition root, anti-patterns, checklists | `keel-ios:architecture` |
| Swift 6 concurrency, actors, stateful-SDK serialisation | `keel-ios:concurrency` |
| Views, view models, display models, navigation, previews, the design system (`CloakUI`) | `keel-ios:screens-and-design-system` |
| Accessibility and localization | `keel-ios:accessibility-and-localization` |
| Repositories, local store, migrations, retention, outbox, backlog sync | `keel-ios:data-and-sync` |
| API clients, the envelope, retries, real-time transport, contract fixtures, error handling | `keel-ios:api-and-errors` |
| Sign-in (OIDC + PKCE via AppAuth), Keychain, encryption at rest, pinning, hardening | `keel-ios:auth-and-security` |
| Third-party SDKs, capabilities, lifecycle, background work, push, deep links | `keel-ios:sdks-and-lifecycle` |
| Logging, signposts, crash diagnostics, correlation, performance | `keel-ios:observability` |
| Swift Testing, fakes, fixtures, snapshots, coverage, scenario tags | `keel-ios:testing` |
| XcodeGen, SwiftLint, configuration, flags, CI, toolchain gotchas, release | `keel-ios:tooling-and-release` |

## Non-negotiables

- **Layering is compiled.** `App → Feature → Data → Foundation`; no feature imports another feature or a Foundation
  primitive. `scripts/check-layers` fails a wrong-way dependency in the gate and in CI.
- **TDD against fakes.** Swift Testing at protocol seams, no backend; contract fixtures from `docs/contracts/` keep
  fakes honest; XCUITest for flows; snapshots for every design-system component.
- **Constructor injection only.** No singletons, globals, `.shared` or service locators; one composition root.
- **Swift 6 strict concurrency.** Actors own mutable infrastructure state; UI types are `@MainActor`.
- **Offline-first, never lose user work.** The local store is the source of truth; writes go through a persisted
  outbox with client ids; no silent drops, no stuck "Sending…".
- **Secrets in the Keychain, sensitive data encrypted at rest.** No secrets in `Config/*.xcconfig`.
- **Accessible and localizable from the first screen.**
- **Privacy-redacted logging.** Ids only; log the server `traceId` on errors; no `print()`.
- Tests proving a spec scenario carry it in `@Test("spec:<capability>/<scenario-slug>")`, or one `.spec(…)` trait
  per scenario (`keel-ios:testing` §18.6), so `keel-specs coverage` finds them; a comment is not a tag.

## Commands

| Task | Command |
|------|---------|
| Generate the project | `xcodegen generate` (then `pod install` if a `Podfile` exists → open `.xcworkspace`) |
| **Full gate — before "done"** | `./scripts/coverage.sh` (lint → layers → generate → build → test → coverage ≥ 90%) |
| Lint only | `swiftlint --strict` |
| Layering only | `scripts/check-layers` |
| Run against the local stack | `../dev.sh up`, then run the `Cloak` scheme (Debug-Local) on a simulator |

## Environment notes

- If `xcode-select` points at CommandLineTools, prefix builds with
  `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- Automated tests run on a dedicated simulator, `Cloak-Tests`, created by `coverage.sh` from the device and
  runtime pinned in `.test-simulator`; keep manual acceptance on other simulators. Warn before `xcodegen generate` or
  `pod install` while Xcode is open.
- The UI-test target is `CloakAppUITests` (the `CloakUI` package owns `CloakUITests`).
- Run `coverage.sh` and other long `xcodebuild` commands as background tasks.

## Naming

```
Packages: Cloak<Layer><Feature>   e.g. CloakFeatureHome, CloakDataHome, CloakFoundationNetwork, CloakUI
Suffixes: …View, …ViewModel, …Route, …Router, …Repository, …Client, …Transport, …Sync, …Store, …Mapper, …DisplayModel, Fake…
```
<!-- keel:end ios -->

## Project notes

The iOS client does all encryption, decryption and (later) AI inference. **Adopted, not scaffolded:** today it is
one XcodeGen target (`Cloak/`) with `CloakTests`, CocoaPods for libsignal and GRDB/SQLCipher (libsignal is not
consumable through SwiftPM), and folders `Feature/` and `Foundation/` rather than Keel's SwiftPM package graph.
Splitting into packages (and the layering check) is a roadmap row; until then keep the folder layering by hand:
Feature never imports another Feature, and Foundation holds no business logic. Gate: `xcodegen generate && pod
install`, `swiftlint lint --strict`, then `scripts/coverage.sh` (≥ 90 % on the app's own sources, views and
platform-edge adapters excluded). The design system tokens are in `docs/DESIGN_SYSTEM.md`. Where Keel's block
above does not hold yet: it describes the target shape R1 builds. There is no package graph or `scripts/check-layers`,
no `Cloak-Tests` simulator (`.test-simulator`), no UI-test target, and `scripts/coverage.sh` does not run SwiftLint
(run `swiftlint lint --strict` first); commands that name them do not apply yet.

**The encryption boundary** (`Foundation/Encryption`, wrapping libsignal):
- Callers see `Data` in and ciphertext out; no libsignal type appears above the boundary. No custom crypto.
- libsignal's identity, prekey, signed-prekey, Kyber-prekey and session stores are backed by GRDB + SQLCipher; the DB
  passphrase is in the Keychain. Private keys never leave the device and are never uploaded.
- **Decrypt and save in one transaction.** The Double Ratchet deletes a message key after decrypting, so looking for a
  stored copy, decrypting, saving the message and queueing its confirmation are one database transaction
  (`MessageReceiver`), for live and fetched messages alike. A stored message is never decrypted again. A failed decrypt is
  permanent: the message is skipped, recorded and counted for the user. A failure of the store, also inside libsignal's
  stores, never counts as one: everything is rolled back and the message is fetched again. Telling the user of a message
  that cannot be opened is what allows its confirmation, after which the server deletes the last copy. So never call
  `markTold` for a notice that was not in sight: go through `NoticeTelling`, which waits for a whole second in sight.
- Plaintext never crosses the boundary outward: not to the transport, a log, a metric or a crash report. A type that
  holds decrypted content never also holds a network or logging collaborator.
- Display order comes from the sender's `sentAt` inside the encrypted payload, never a server timestamp.

**Transport** (`MessageTransport` protocol; WebSocket today, long-poll fallback on the roadmap): moves opaque
ciphertext only; features depend on the protocol, tests on a fake; errors surface as UI state (failed badge, error
banner), never a silently dropped message. Envelopes match `docs/contracts/` fixtures.

**On-device AI** (roadmap): behind a `LocalAssistant` protocol in its own Foundation module; prompts and responses
never leave the device (no network, log or analytics); the model loads off the main actor within a memory budget.

**Privacy in the UI:** views and errors never show another user's PII or a raw payload; logs use `%{private}` by
default and carry identifiers and status only.
