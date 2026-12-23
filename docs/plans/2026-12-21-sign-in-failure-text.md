# Sign-in screen and failure text Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A cancelled sign-in shows no error, each sign-in failure says why, sign-in is unit-tested in its own view
model, and a key-load failure after setup shows an error screen instead of a blank one.

**Architecture:** `KeycloakAuthService` throws a typed `SignInError`, mapped from AppAuth's `NSError` by a pure
`SignInErrorMapper` beside it. `SignInViewModel` (Feature/Onboarding) owns the sign-in state and text; `SignInView`
renders it. `SetupCompletion` (Feature/Onboarding) loads the key store after setup and returns ready or keys
unavailable; `RootView` only switches screens.

**Tech Stack:** Swift 6, SwiftUI (iOS 17), AppAuth-iOS 1.7, GRDB/SQLCipher, Swift Testing, XcodeGen + CocoaPods.

**Spec:** `docs/specs/changes/2026-12-21-sign-in-failure-text/design.md` (+ its delta in `specs/onboarding/`)

**Change:** `docs/specs/changes/2026-12-21-sign-in-failure-text/`

## Pinned inputs

| Input | Version | Commit |
|-------|---------|--------|
| `docs/specs/changes/2026-12-21-sign-in-failure-text/design.md` | 1.1 | `0328ed3392d8` |
| `docs/specs/changes/2026-12-21-sign-in-failure-text/specs/onboarding/spec.md` | — | `1804631d5419` |
| `docs/specs/capabilities/onboarding/spec.md` | — | `1804631d5419` |

## Scenario coverage

| Capability / Scenario | Task | Test | Tag |
|-----------------------|------|------|-----|
| `onboarding` / Successful sign-in goes on to key setup | Task 3 | `SignInViewModelTests.successfulSignIn_returnsTokenOnce_andShowsNoError` | `spec:onboarding/successful-sign-in-goes-on-to-key-setup` |
| `onboarding` / A second tap while signing in is ignored | Task 3 | `SignInViewModelTests.secondTapWhileSigningIn_startsNoSecondSignIn` | `spec:onboarding/a-second-tap-while-signing-in-is-ignored` |
| `onboarding` / Cancelled sign-in shows no error | Task 3 | `SignInViewModelTests.cancelAfterFailure_clearsTheMessage_andAllowsAnotherTap` | `spec:onboarding/cancelled-sign-in-shows-no-error` |
| `onboarding` / Offline sign-in says offline | Task 3 | `SignInViewModelTests.offline_saysOffline` | `spec:onboarding/offline-sign-in-says-offline` |
| `onboarding` / Unavailable sign-in service says try later | Task 3 | `SignInViewModelTests.unavailable_saysTryLater` | `spec:onboarding/unavailable-sign-in-service-says-try-later` |
| `onboarding` / Other sign-in failure shows a generic failure | Task 3 | `SignInViewModelTests.otherFailureOrNoWindow_showsGenericFailure` | `spec:onboarding/other-sign-in-failure-shows-a-generic-failure` |
| `onboarding` / Setup reaches ready | existing | `SetupKeysViewModelTests.reachesReadyOnSuccess` | `spec:onboarding/setup-reaches-ready` |
| `onboarding` / Failed setup shows failed | existing | `SetupKeysViewModelTests.reachesFailedOnPublishError` | `spec:onboarding/failed-setup-shows-failed` |
| `onboarding` / Retry after failure reaches ready | existing | `SetupKeysViewModelTests.retryAfterFailureReachesReady` | `spec:onboarding/retry-after-failure-reaches-ready` |
| `onboarding` / Unloadable keys after setup show the key error | Task 4 | `SetupCompletionTests.missingOrUnreadableKeys_areKeysUnavailable_withTheKeyErrorText` | `spec:onboarding/unloadable-keys-after-setup-show-the-key-error` |

## Global Constraints

- Messages, exact text (design, Locked decisions):
  - offline: "You're offline. Check your connection and try again."
  - unavailable: "Cloak's sign-in service isn't available right now. Try again in a moment."
  - anything else, and no window: "Couldn't sign in. Try again."
  - cancelled: no message.
  - key error screen: title "Encryption keys unavailable", message "Cloak couldn't load this device's encryption keys. Please restart the app."
- Message type is `LocalizedStringResource`; tests compare `String(localized:)`.
- Never show or log an error's description or `localizedDescription`; log domains, codes and case names only.
- Cancel logs at info level; every other sign-in failure at error level.
- The access token stays in memory only.
- iOS rules digest (`.claude/rules/app/ios.md`), verbatim:
  - Layers are compiled: App → Feature → Data → Foundation, with `<App>UI` at Foundation level; no feature imports
    another feature or a Foundation package other than `<App>UI`. `scripts/check-layers` fails a wrong-way dependency.
  - Packages are named `<App><Layer><Feature>`; a type's suffix (`View`, `ViewModel`, `Route`, `Router`, `Repository`,
    `Client`, `Transport`, `Sync`, `Store`, `Mapper`, `DisplayModel`) names its file; fakes are `Fake…`.
  - Swift 6, complete concurrency checking: actors own stateful infrastructure; UI types are `@MainActor`, written
    explicitly; one serial path per stateful SDK; no `@unchecked Sendable` without a comment naming the invariant.
  - Constructor injection from one composition root; no singletons, `.shared`, `@Environment` DI or `try!` at startup.
  - Dumb views; `@MainActor @Observable` view models (never `ObservableObject`); display mappers; `NavigationStack` with
    enum routes; previews from fakes.
  - One `Client` per API with timeouts; the `{data, errors, traceId}` envelope decoded once in Foundation; tolerant
    decoding; retries only for idempotent calls; idempotency keys on writes; `X-App-Version` on every request.
  - Labels, Dynamic Type and contrast from the first screen; String Catalogs; `performAccessibilityAudit` in UI tests.
  - `os.Logger` with privacy: ids only, the server `traceId` on failures; never `print()`.
  - Swift Testing on fakes, no backend; in-memory GRDB; contract fixtures; XCUITest for flows; coverage ≥ 90%; tests
    proving a scenario carry `spec:<capability>/<scenario-slug>`.
  - Run `./scripts/coverage.sh` in `app/` before reporting done.
- Project: new files need `xcodegen generate -q && pod install` in `app/` (check `pgrep -x Xcode` first and warn if
  Xcode is open). Tests run on the simulator "iPhone 17e" only, never "iPhone 17"; shut it down afterwards.
- `AuthService.swift` and `*View.swift` are excluded from coverage (`scripts/coverage.sh`); logic that needs tests
  lives elsewhere.

## Review Focus

1. A `URLError` that is the error itself (not under `NSUnderlyingErrorKey`) — expect the same offline/unavailable
   mapping. Test in Task 2: `bareURLError_isClassifiedLikeAWrappedOne`.
2. An HTTP 4xx under `-5`/`-6` (for example 404 on discovery) — expect `failed`, not `unavailable`. Test in Task 2:
   `http4xxUnderNetworkOrServerError_isFailed`.
3. An OAuth error in the registration domain or with `access_denied` (−4) — expect `failed`. Test in Task 2:
   `otherOAuthErrors_areFailed`.
4. A login that throws a non-`SignInError` (a programming slip in the fake or a future service) — expect the generic
   message, not a crash. Test in Task 3: `nonSignInError_showsGenericFailure`.
5. A key row whose bytes are not a valid identity — expect keys unavailable, not a crash. Covered by Task 4's scenario
   test (unreadable case).

## Living-plan log

| Date | Type | Note |
|------|------|------|
| 2026-12-21 | deviation | The design puts `signInError(for:)` on `KeycloakAuthService`; it lives on `SignInErrorMapper` in `SignInError.swift` instead, because `AuthService.swift` is excluded from coverage. Same boundary, same behaviour. |
| 2026-12-22 | ruling | Scenario tags use Cloak's `@Test("spec:<cap>/<slug>")` form, not keel-ios implementer.md's `// spec:` comment (the project's convention, read by `keel-specs coverage`). |
| 2026-12-22 | ruling | Tasks 1–3 ran targeted suites and SwiftLint; the full `coverage.sh` ran once in Task 4 (246/246, 97.6%). |
| 2026-12-22 | ruling | `keel-ios:implementer` is not a registered agent type in this harness; general-purpose agents followed `keel-ios/agents/implementer.md`. |
| 2026-12-22 | ruling | Footnote `.red` contrast for the sign-in message (plan-mandated, kept from today's look) is left for the stack reviewer to judge at definition of done. |
| 2026-12-22 | deferred | Task 1: `lookupError(for:)` builds `URLErrorCause(url.code)` twice. |
| 2026-12-22 | deferred | Task 2: `CancellationError` maps to `failed`; `Log.kind` interpolates the `SignInError` case (an explicit switch would be safer if a case gains a payload); no test pins cancel's precedence over a URL error. |
| 2026-12-22 | deferred | Task 3: no VoiceOver announcement when a failure appears; no `ScrollView` at accessibility sizes; logger category is `app`; `topViewController()` is the root, not the top-most (moved unchanged). |
| 2026-12-22 | deferred | Task 4: `SignInViewModel` is built on every `RootView.init` (State keeps the first); `SetupCompletionTests` leaves temp files and holds three fixtures in one test; a schema-less database logs a SQLite kind, not `missing`; a token with no `sub` or a bad `ProtocolAddress` still falls through to key setup (pre-existing). |
| 2026-12-22 | deviation | `./scripts/check-layers` does not exist in `app/` yet (R1); not run. |
| 2026-12-23 | deviation | Definition-of-done fix (stack review): the sign-in message is primary-colour text beside a red icon hidden from VoiceOver (red footnote text failed WCAG AA on white), VoiceOver announces it, and the content sits in `ViewThatFits` (centred, scrolls only at accessibility sizes). Design amended to 1.1. View-only; no unit test (views are excluded from coverage); checked in the manual run below. |
| 2026-12-23 | manual acceptance | `./dev.sh up` + `bootRun`, Debug-Local build on iPhone 17e, user tapping, controller checking screenshots and the app log. (1) Closing the Keycloak sheet: no message; log `domain=org.openid.appauth.general code=-3 underlying=com.apple.AuthenticationServices.WebAuthenticationSession/1`, `case=cancelled` at info. (2) Keycloak stopped: "Cloak's sign-in service isn't available right now. Try again in a moment." beside the red icon; log `code=-5 underlying=NSURLErrorDomain/-1004`, `case=unavailable` at error. (3) Keycloak back, sheet closed again: the earlier message cleared. (4) alice signed in: key setup, then the Chats screen. Pass. |
| 2026-12-23 | deviation | Manual "Mac offline" check not run: it would cut the user's own connection during the session. The offline mapping is covered by `SignInErrorMapperTests.networkErrorOverOfflineURLError_isOffline` and `SignInViewModelTests.offline_saysOffline`. |
| 2026-12-23 | deferred | Definition-of-done round 1 (all three reviewers approved at 2452d40): design 1.1 says "in a `ScrollView`" where the code uses `ViewThatFits` (falls back to a `ScrollView`), and its Amendments row is dated 2026-12-22 for a 2026-12-23 commit — wording only; the VoiceOver announcement has not been heard with VoiceOver on (a sheet closing could cut it off; a short delay is the usual fix if so); sign-in failures are logged twice (service and view model), as the design asks. |

---

### Task 1: Shared URL error cause

**Agent:** `keel-ios:implementer`. **Load:** `keel-ios:api-and-errors`, `keel-ios:testing`.

**Files:**
- Create: `app/Cloak/Foundation/Network/URLErrorCause.swift`
- Modify: `app/Cloak/Foundation/Network/UserLookupClient.swift:77-94` (use it; delete `offlineCodes` / `unreachableCodes`)
- Test: `app/CloakTests/Foundation/Network/URLErrorCauseTests.swift`

**Interfaces:**
- Produces: `enum URLErrorCause: Equatable, Sendable { case offline, unreachable; init?(_ code: URLError.Code) }`.
  Offline: `.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff`.
  Unreachable: `.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .timedOut`. Anything else: `nil`.

- [ ] **Step 0:** `keel-specs pins docs/plans/2026-12-21-sign-in-failure-text.md` → OK.
- [ ] **Step 1: Failing tests** — `offlineCodes_areOffline` (each of the 4 codes → `.offline`),
  `unreachableCodes_areUnreachable` (each of the 4 → `.unreachable`), `otherCodes_areNil` (`.badURL`, `.cancelled`,
  `.secureConnectionFailed` → `nil`).
- [ ] **Step 2:** run `-only-testing:CloakTests/URLErrorCauseTests` → fails to compile (type missing).
- [ ] **Step 3:** implement `URLErrorCause`; switch `HTTPUserLookupClient.lookupError(for:)` to
  `URLErrorCause(url.code)` (`.offline` → `.offline`, `.unreachable` → `.unavailable`).
- [ ] **Step 4:** run `URLErrorCauseTests` and `UserLookupClientTests` → all pass.
- [ ] **Step 5:** `swiftlint lint --strict --quiet`, then commit `refactor: share the URL error cause`.

### Task 2: Typed sign-in error at the auth boundary

**Agent:** `keel-ios:implementer`. **Load:** `keel-ios:api-and-errors`, `keel-ios:auth-and-security`,
`keel-ios:observability`, `keel-ios:testing`.

**Files:**
- Create: `app/Cloak/Foundation/Auth/SignInError.swift`
- Modify: `app/Cloak/Foundation/Auth/AuthService.swift` (throw `SignInError`; log AppAuth's error before mapping)
- Modify: `app/Cloak/Foundation/Diagnostics/Log.swift` (`SignInError` case)
- Test: `app/CloakTests/Foundation/Auth/SignInErrorMapperTests.swift`; the `Log.kind` test goes beside the lookup one
  in `app/CloakTests/Foundation/Network/WrappedResponseTests.swift`

**Interfaces:**
- Consumes: `URLErrorCause` (Task 1).
- Produces:
  - `enum SignInError: Error, Equatable, Sendable { case cancelled, offline, unavailable, failed }`
  - `enum SignInErrorMapper { static func signInError(for error: any Error) -> SignInError; static func diagnostic(for error: any Error) -> String }`
  - `AuthService.login(presenting:)` documents that it throws only `SignInError`.
  - `Log.kind(of: SignInError)` → `"signIn case=<case>"`.

- [ ] **Step 0:** pins OK.
- [ ] **Step 1: Failing tests.** Build `NSError`s by hand with the literal domains `"org.openid.appauth.general"`,
  `"org.openid.appauth.oauth_authorization"`, `"org.openid.appauth.oauth_token"`,
  `"org.openid.appauth.oauth_registration"`, `"org.openid.appauth.remote-http"`, wrapping with `NSUnderlyingErrorKey`:
  - `userOrProgramCancel_isCancelled`: general −3 and −4 → `.cancelled`.
  - `networkErrorOverOfflineURLError_isOffline`: general −5 over `URLError(.notConnectedToInternet)` → `.offline`.
  - `networkErrorOverUnreachableURLError_isUnavailable`: general −5 over `URLError(.timedOut)` → `.unavailable`.
  - `http5xxOr429UnderNetworkOrServerError_isUnavailable`: −5 and −6 over remote-http 500, 503, 429 → `.unavailable`.
  - `oauthServerErrorOrTemporarilyUnavailable_isUnavailable`: authorization and token domains, codes −7 and −8 →
    `.unavailable`.
  - `bareURLError_isClassifiedLikeAWrappedOne` (Review Focus 1).
  - `http4xxUnderNetworkOrServerError_isFailed` (Review Focus 2): remote-http 404 and 400.
  - `otherOAuthErrors_areFailed` (Review Focus 3): authorization −4, registration −7.
  - `authErrorsAndUnknownErrors_areFailed`: `KeycloakAuthService.AuthError.misconfigured`, `.noToken`, a plain
    `NSError(domain: "x", code: 1)` → `.failed`.
  - `diagnostic_namesDomainsAndCodes_only`: general −5 over remote-http 503 with a `NSLocalizedDescriptionKey` of
    `"secret body"` → `"domain=org.openid.appauth.general code=-5 underlying=org.openid.appauth.remote-http/503"`, and
    the result does not contain `"secret"`. No underlying error → `"underlying=-"`.
  - In the `Log.kind` suite: `signInError_logsTheCaseName` → `Log.kind(of: SignInError.unavailable) == "signIn case=unavailable"`.
- [ ] **Step 2:** run `SignInErrorMapperTests` → fails to compile.
- [ ] **Step 3:** implement. Check cancel first, then the `URLError` (the error itself or one level down), then
  remote-http 429/500–599, then OAuth −7/−8 in the authorization or token domain; else `.failed`. Use AppAuth's
  constants (`OIDGeneralErrorDomain`, …) in the mapper. In `KeycloakAuthService.login`, wrap the discovery and
  authorization steps so any thrown error is logged once (`Log.logger(category: "auth")`, `diagnostic(for:)`, public
  privacy; info for cancel, error otherwise) and rethrown as `signInError(for:)`.
- [ ] **Step 4:** run `SignInErrorMapperTests`, `WrappedResponseTests` → pass.
- [ ] **Step 5:** lint, commit `feat: typed sign-in errors at the auth boundary`.

### Task 3: SignInViewModel and SignInView

**Agent:** `keel-ios:implementer`. **Load:** `keel-ios:screens-and-design-system`,
`keel-ios:accessibility-and-localization`, `keel-ios:concurrency`, `keel-ios:testing`.

**Files:**
- Create: `app/Cloak/Feature/Onboarding/SignInViewModel.swift`, `app/Cloak/Feature/Onboarding/SignInView.swift`
- Create: `app/CloakTests/Feature/Onboarding/SignInViewModelTests.swift` (with a `FakeAuthService` in the same file
  or `app/CloakTests/TestDoubles/FakeAuthService.swift`)

**Interfaces:**
- Consumes: `AuthService`, `SignInError` (Task 2).
- Produces:
  - `@MainActor @Observable final class SignInViewModel { enum State: Equatable { case idle, signingIn, failed(LocalizedStringResource) }; private(set) var state: State; init(auth: AuthService); func signIn(presenting: UIViewController?) async -> String? }`
  - `signIn` returns the token on success and `nil` otherwise; while `state == .signingIn` it returns `nil` at once
    without calling `auth`. It logs as the Global Constraints say, with `Log.kind(of:)`.
  - `struct SignInView: View { let model: SignInViewModel; let onSignedIn: (String) -> Void }`: the logo (96 pt, corner
    radius 22), "Cloak" in `.largeTitle.bold()`, the message in `.footnote` red with
    `accessibilityIdentifier("signInError")`, and the button "Sign in" / "Signing in…" disabled while signing in. It
    finds the presenter (moved from `RootView.topViewController()`) and calls `onSignedIn` with a returned token.
  - `FakeAuthService: AuthService`: a queue of results (`String` or `Error`), a `calls` count, and an optional gate
    that holds `login` until the test releases it.

- [ ] **Step 0:** pins OK.
- [ ] **Step 1: Failing tests** (each tagged as in Scenario coverage; compare text with `String(localized:)`):
  - `successfulSignIn_returnsTokenOnce_andShowsNoError`: fake returns `"tok"` → result `"tok"`, `calls == 1`,
    `state == .idle`.
  - `secondTapWhileSigningIn_startsNoSecondSignIn`: gate the fake; start one `signIn`, then call again → second returns
    `nil`; release → first returns the token; `calls == 1`.
  - `cancelAfterFailure_clearsTheMessage_andAllowsAnotherTap`: fail with `.offline`, then `.cancelled` → `state == .idle`;
    a third call reaches the fake (`calls == 3`).
  - `offline_saysOffline`, `unavailable_saysTryLater`: the exact texts.
  - `otherFailureOrNoWindow_showsGenericFailure`: `.failed` → generic text; `signIn(presenting: nil)` → generic text and
    `calls` unchanged.
  - `nonSignInError_showsGenericFailure` (Review Focus 4): fake throws `URLError(.badURL)` → generic text.
- [ ] **Step 2:** `xcodegen generate -q && pod install`; run `SignInViewModelTests` → fails to compile.
- [ ] **Step 3:** implement the view model, then `SignInView` with a preview from `FakeAuthService`-like literal
  states (previews must not depend on test code; use a tiny preview-only `AuthService` in the view file).
- [ ] **Step 4:** run `SignInViewModelTests` → pass.
- [ ] **Step 5:** lint, commit `feat: sign-in view model and view`.

### Task 4: Key load after setup, RootView wiring, README

**Agent:** `keel-ios:implementer`. **Load:** `keel-ios:architecture`, `keel-ios:data-and-sync`,
`keel-ios:screens-and-design-system`, `keel-ios:testing`.

**Files:**
- Create: `app/Cloak/Feature/Onboarding/SetupCompletion.swift`
- Modify: `app/Cloak/Feature/Conversation/RootView.swift` (use `SignInView`/`SignInViewModel`; `SetupCompletion`; key
  error screen; delete `error`, `signingIn`, `signInTapped`, `signIn`, `topViewController`, `onSetupComplete`'s
  string errors, `loadSignalKeyStore`)
- Modify: `app/README.md` (sign-in and onboarding paragraphs)
- Test: `app/CloakTests/Feature/Onboarding/SetupCompletionTests.swift`

**Interfaces:**
- Consumes: `SignInViewModel`, `SignInView` (Task 3); `SignalKeyStore.loadLocalIdentity(_:)`.
- Produces:
  - `enum SetupCompletion { case ready(SignalKeyStore), keysUnavailable; static func resolve(database: DatabaseQueue) -> SetupCompletion; static let keyErrorTitle: LocalizedStringResource; static let keyErrorMessage: LocalizedStringResource }`
  - `resolve` logs `missing` (no identity row) or `Log.kind(of:)` the read error, at error level, then returns
    `.keysUnavailable`.
  - `RootView` holds `@State private var signInModel: SignInViewModel` (built in `init` from `auth`) and
    `@State private var keysUnavailable = false`; when `keysUnavailable`, it shows
    `ErrorStateView(title: SetupCompletion.keyErrorTitle, message: SetupCompletion.keyErrorMessage)`.

- [ ] **Step 0:** pins OK.
- [ ] **Step 1: Failing test** `missingOrUnreadableKeys_areKeysUnavailable_withTheKeyErrorText` (tagged): an opened
  `EncryptedDatabase` with no identity row → `.keysUnavailable`; one whose `local_identity` row holds bytes that are not
  an identity key pair → `.keysUnavailable`; the two texts equal the Global Constraints' key error text. Plus
  `storedIdentity_isReady`: after `GRDBDeviceKeyVault` persists an identity → `.ready`.
- [ ] **Step 2:** `xcodegen generate -q && pod install`; run `SetupCompletionTests` → fails to compile.
- [ ] **Step 3:** implement `SetupCompletion`, then rewire `RootView`; its body order: persistence failure, key error,
  conversation list, key setup, sign-in. Update `app/README.md`.
- [ ] **Step 4:** run `SetupCompletionTests` → pass; then the full gate: `swiftlint lint --strict --quiet` and
  `SIM="iPhone 17e" ./scripts/coverage.sh` → all tests pass, coverage ≥ 90%.
- [ ] **Step 5:** commit `feat: key error screen after setup; RootView switches screens`.
- [x] **Step 6: Manual acceptance** (design, Testing) with `./dev.sh up` if the stack is available: sign in reaches
  key setup; closing the sheet shows no message; Keycloak stopped shows the unavailable text; the Mac offline (the simulator shares its network) shows the
  offline text. Record the result, or why it was not run, in the living-plan log.
