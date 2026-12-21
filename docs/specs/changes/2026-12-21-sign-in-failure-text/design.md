# Sign-in screen and failure text — Design

- **Status:** Approved 2026-12-21
- **Version:** 1.1
- **Date:** 2026-12-21
- **Branch:** `feature/2026-12-21-sign-in-failure-text`
- **Roadmap feature:** none; an adoption follow-up (sign-in cancel shown as a failure), done ahead of H5 and the 401
  sign-out follow-up, which both need a sign-in state the app can reset
- **Builds on:** `changes/archive/2026-06-20-slice-1-onboarding-keys`; the typed lookup failures of
  `small-change/lookup-failure-text`
- **Capabilities:** modified `onboarding` (Sign-in screen added; Key setup screen modified)
- **Contracts:** none (Keycloak's OIDC endpoints are a standard, not a Cloak contract)

## Why
Closing the Keycloak sign-in sheet shows "Sign-in failed" in red, as if something broke. Every other failure shows the
same two words, so an offline user, a Keycloak outage and a real fault look alike. The sign-in flow lives inside
`RootView`, which is checked only by hand, so none of this is unit-tested. The same `RootView` error value carries the
key-store messages set after key setup, but only the sign-in screen shows it, so a key-load failure after setup leaves
a blank screen.

## What changes
- A sign-in screen requirement: one attempt at a time, success goes on to key setup, a cancelled sign-in shows no error,
  and a failed one says why — see [`specs/onboarding/spec.md`](specs/onboarding/spec.md)
- `AuthService.login` throws a typed `SignInError` instead of AppAuth's `NSError`
- Sign-in moves out of `RootView` into `SignInViewModel` and `SignInView` in `Feature/Onboarding/`
- A key-load failure after setup shows a fixed error screen instead of a blank one — see the modified Key setup
  screen requirement in [`specs/onboarding/spec.md`](specs/onboarding/spec.md)
- The offline and unreachable URL error lists move out of the lookup client into one shared place
- The log line for a sign-in failure names the case and AppAuth's error domain and code

## Goals / Non-goals / Anti-goals
- **Goals:** cancel is not a failure; each failure cause has its own message; the sign-in flow is unit-tested; `RootView`
  is left switching screens only, with the key error screen beside the storage one.
- **Non-goals:** a retry button beyond the existing Sign in button; token refresh or sign-out on 401 (its own feature);
  keeping the token beyond memory; changing the Keycloak theme; key setup's own "Couldn't finish setup." text.
- **Anti-goals:** a cancelled sign-in that leaves an earlier error on screen; a message that quotes AppAuth's or
  Keycloak's text, or any URL; a log line carrying an error's description (it can hold the server's response body); a
  second sheet opened by a double tap; the path from sign-in to key setup breaking.

## Locked decisions

| Decision | Choice | Alternatives considered | Why |
|----------|--------|-------------------------|-----|
| Where AppAuth errors are classified | `KeycloakAuthService`, through a static `signInError(for:)` that tests call with hand-made `NSError`s | Classify in the view model or view | keel-ios api-and-errors §14.1: typed errors per boundary; the Feature layer must not know AppAuth's domains |
| Error type | `SignInError { cancelled, offline, unavailable, failed }` | Reuse `UserLookupError` | Different boundary; sign-in has no `notFound` or `unauthorized` |
| Sign-in state | `SignInViewModel` (`@MainActor @Observable`) with `idle`, `signingIn`, `failed(LocalizedStringResource)` | Keep it in `RootView` (option 1); classify in `RootView` (option 2) | The user chose this: the flow becomes testable, `RootView` shrinks, and the 401 follow-up gets a state it can reset |
| Where the text lives | The view model (Feature layer) | On `SignInError` (Foundation) | Like #38's `StartConversationViewModel`, the Feature layer owns the text; Foundation carries no UI text |
| Message type | `LocalizedStringResource` | `String`, as #38's lookup screen uses | Localisable, like `Launch.swift` and `ErrorStateView`; #38's `String` is left as it is (not this change) |
| Key-load failure after setup | `RootView` shows `ErrorStateView` with title "Encryption keys unavailable" and message "Cloak couldn't load this device's encryption keys. Please restart the app.", one text for both missing and unreadable keys | Keep the two messages, still unseen (the user chose to show a screen); show them in key setup | Fixes the blank screen with the pattern `RootView` already uses for storage; the log line tells the two causes apart |
| Cancel | Back to `idle`, which also clears an earlier failure's message | Leave an earlier message showing | The user started a fresh attempt; the old message no longer applies |
| No window to present from | `failed` with the generic message | Keep "No window to present sign-in" | That text is for developers (§14.2: never show a raw error) |
| Shared URL error lists | A small Foundation/Network helper that both the lookup client and the auth service use | Copy the lists | One place decides what "offline" means for the whole app |

Messages (exact text):

| Cause | Message |
|---|---|
| Cancelled | none |
| Offline | "You're offline. Check your connection and try again." |
| Unavailable | "Cloak's sign-in service isn't available right now. Try again in a moment." |
| Anything else | "Couldn't sign in. Try again." |

## Component map
- **app** — `Foundation/Auth/AuthService.swift` (typed error, classification), `Foundation/Network` (shared URL error
  lists), `Feature/Onboarding/SignInViewModel.swift` and `SignInView.swift` (new), `Feature/Conversation/RootView.swift`
  (sign-in state removed; key error screen), `Foundation/Diagnostics/Log.swift` (sign-in case).

## End-to-end flow
1. `RootView` shows `SignInView` while there is no token.
2. The user taps Sign in; the view finds the window's root view controller and calls `signIn(presenting:)`.
3. The view model goes to `signingIn` (a second call while signing in is ignored) and calls `AuthService.login`.
4. On a token, the view model goes back to `idle` and hands the token on; `RootView` stores it and shows key setup, as
   today.
5. On `SignInError.cancelled`, the view model goes to `idle` with no message. On any other error it goes to
   `failed(<message>)` and the view shows the message above the button.

## Component detail
- **Classification** (`signInError(for:)`), checked in this order:
  - `OIDGeneralErrorDomain` −3 (user cancelled) or −4 (program cancelled) → `cancelled`.
  - An underlying `URLError` (via `NSUnderlyingErrorKey`, one level down, or the error itself) in the offline list →
    `offline`; in the unreachable list → `unavailable`.
  - An underlying `OIDHTTPErrorDomain` error whose code (the HTTP status) is 429 or 500–599 → `unavailable`.
  - An OAuth error (`OIDOAuthAuthorizationErrorDomain` or `OIDOAuthTokenErrorDomain`) with code −7 (`server_error`) or
    −8 (`temporarily_unavailable`) → `unavailable`.
  - Anything else, including `AuthError.misconfigured` and `.noToken` → `failed`.
- **Logging:** `RootView`'s log line moves to the view model. It logs at error level for every case but `cancelled`,
  which is logged at info level. `Log.kind` gains `signIn case=<case>`. The auth service logs AppAuth's original error as
  `domain=<domain> code=<code>` (plus the underlying error's domain and code) before it maps it; never its description.
- **View:** the logo, "Cloak" title, message and button as today, with "Signing in…" while signing in, in a
  `ScrollView` so nothing clips at accessibility sizes. The message is `.footnote` in the primary colour beside a red
  warning icon hidden from VoiceOver (red footnote text fails WCAG AA contrast on white), with
  `accessibilityIdentifier("signInError")`; VoiceOver announces it when it appears.

- **Key load after setup:** loading the key store after setup moves out of `RootView` into a unit that tests can
  call with an in-memory database, returning the store or a key-load failure; `RootView` shows the key error screen on
  the failure. It logs `missing` or `Log.kind` of the read error, as today.

## Error handling & resilience

| Failure | Behaviour |
|---------|-----------|
| User closes the sheet | No message; Sign in is enabled again |
| Device offline during discovery or the token exchange | "You're offline…" |
| Keycloak unreachable, timing out, 5xx or 429, or OAuth `server_error` / `temporarily_unavailable` | "Cloak's sign-in service isn't available right now…" |
| Keys missing or unreadable after setup | Key error screen: "Encryption keys unavailable" |
| Misconfigured redirect, no token in the response, other OAuth errors, no window | "Couldn't sign in. Try again." |

## Privacy & security gate

| Data | Where | Justification |
|------|-------|---------------|
| AppAuth error domain and code | app log | Diagnoses sign-in faults; carries no token, `sub` or response body |

The access token stays in memory only, as today.

## Testing
- **Automated:** `KeycloakAuthService.signInError(for:)` with hand-made `NSError`s for every row of the classification;
  `SignInViewModel` with a fake `AuthService` for every delta scenario, tagged
  `spec:onboarding/<scenario-slug>`; the key-load unit with a missing and an unreadable identity; the moved URL error lists keep the lookup client's tests green; the `Log.kind`
  sign-in case.
- **Manual acceptance:** with `./dev.sh up`, sign in and reach key setup; tap Sign in, close the sheet, and see no
  message; stop Keycloak, tap Sign in, and see the unavailable message; turn on airplane mode, tap Sign in, and see the
  offline message.

## Open risks & deferred

| Item | Owner feature |
|------|-------------|
| A 401 should return to sign-in or refresh the token | 401 sign-out follow-up |
| Key setup's failure shows no cause and logs nothing | later follow-up |
| #38's lookup text is `String`, not `LocalizedStringResource` | R1 (String Catalog) |
| Logout wipe; minimum app version | H5 |
| The redirect URI scheme | H4 |

## Builder's discretion
- How the token gets from the view model to `RootView` (a callback, or an observed property), as long as a test proves
  success hands it on exactly once.
- The name and shape of the shared URL error helper and of the key-load unit.
- Whether `SignInView` takes the view model or bindings, and its previews.

## Amendments

| Date | Version | Change |
|------|---------|--------|
| 2026-12-22 | 1.1 | Sign-in message: primary-colour text beside a red icon (contrast), VoiceOver announcement, `ScrollView` — from the definition-of-done stack review |
