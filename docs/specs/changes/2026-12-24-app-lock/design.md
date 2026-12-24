# App lock and saved sign-in — Design

- **Status:** Approved 2026-12-24
- **Version:** 1.1
- **Date:** 2026-12-24
- **Branch:** `feature/2026-12-24-app-lock`
- **Roadmap feature:** none; an adoption follow-up (401 refresh or sign-out), grown into an app lock at the user's request
- **Builds on:** `changes/archive/2026-12-21-sign-in-failure-text` (`SignInViewModel`, `SignInError`);
  `small-change/lookup-failure-text`
- **Capabilities:** new `app-lock`, `sign-in-session` · modified `onboarding`, `user-lookup`
- **Contracts:** none (Keycloak's OIDC endpoints are a standard, not a Cloak contract; the server is unchanged)

## Why
The app keeps only the access token, which lasts 5 minutes, and never renews it. After that, lookup, backlog sync,
opening a chat and first messages to new people fail until the app is relaunched, and every relaunch needs a full
Keycloak sign-in, even to read messages already on the phone. The user wants to open Cloak with Face ID or a PIN and be
signed in.

## What changes
- Cloak locks at launch and after a minute away; Face ID, Touch ID or the iPhone's passcode opens it — see
  [`specs/app-lock/spec.md`](specs/app-lock/spec.md)
- The sign-in is saved on the device, restored after unlocking and renewed automatically; history opens offline — see
  [`specs/sign-in-session/spec.md`](specs/sign-in-session/spec.md)
- A sign-in ends only when Keycloak rejects it, and ending it keeps messages and keys
- An iPhone holding one account's messages refuses a sign-in from another account
- Every Keycloak sign-in asks for credentials, and the sign-in screen gains the ended and refused-account messages — see
  [`specs/onboarding/spec.md`](specs/onboarding/spec.md)
- A lookup refused after renewal no longer says to relaunch — see [`specs/user-lookup/spec.md`](specs/user-lookup/spec.md)
- The realm states the 30-day limit for saved sign-ins

## Goals / Non-goals / Anti-goals
- **Goals:** someone holding an unlocked iPhone cannot read Cloak; a regular user never sees the Keycloak page; saved
  history opens with no network; no request fails only because the access token ran out.
- **Non-goals:** a sign-out button and data wipe (H5); a separate Cloak PIN; settings for the lock; fetching or renewing
  in the background; reconnecting a dropped chat socket; protecting a compromised (jailbroken) device; H2's server 503.
- **Anti-goals:** a lock that shows a message for even a moment; losing messages, keys or an unsent draft because of a
  lock or an ended sign-in; signing the user out because the network or Keycloak is down; one account seeing another's
  messages; a token in a log.

## Locked decisions

| Decision | Choice | Alternatives considered | Why |
|----------|--------|-------------------------|-----|
| **Approach** (picked by the user) | A: the app covers itself until unlocked; the sign-in is in the device-only Keychain and messages stay in SQLCipher as today | B: iOS releases the sign-in only after Face ID; C: the database key too | A covers someone holding the unlocked phone. B would stop background fetching after a restart and C background decryption, both needed by Feature 7. B or C can be added later |
| When it locks (picked by the user) | At launch, and on return after 60 s or more in the background, whenever someone is signed in and the iPhone has a passcode, even if saving the sign-in failed; the content is covered at once | Every time; only when fully closed | Quick switches stay smooth; a phone left lying around is protected |
| What a PIN is | The iPhone's passcode (`LAPolicy.deviceOwnerAuthentication`) | A Cloak PIN | Nothing to store, reset or protect from guessing |
| Measuring time away | A monotonic clock that runs while the phone sleeps (`ContinuousClock`) | `Date` | Changing the phone's clock must not skip the lock |
| No passcode on the iPhone | No lock, and the sign-in is not saved: sign in at each launch, as today | Refuse to run; lock with no way in | Nothing could protect the saved sign-in |
| Long-lived sign-in | `cloak-ios` asks for the `offline_access` scope; the realm states `offlineSessionIdleTimeout` 2592000 (30 days since last renewal), with no overall limit | Raise the SSO session limits | SSO limits also cover the browser session and stay at 30 min / 10 h. Tested on Keycloak 26.0.8: `cloak-ios` may already ask for the scope, and 30 days is the default |
| Where the sign-in is stored | Keychain, `AfterFirstUnlockThisDeviceOnly` | `WhenPasscodeSetThisDeviceOnly` | Keel's rule (keel-ios:auth-and-security §16.1), and Feature 7 needs it while the phone is locked. The no-passcode case is handled by the app |
| Renewal | One shared session component gives out tokens: renews shortly before expiry, one renewal at a time, and once more after a 401 | Each client renews | Renewal tokens work once, so two renewals at the same time would end the session |
| Second 401 with a renewed token | Fail that request; stay signed in | Sign out (keel-ios:auth-and-security §9.2) | Until H2 the server answers 401 when it cannot reach Keycloak; signing out would turn an outage into a sign-out |
| Lost renewal reply | Accept it: the next renewal is rejected and the user signs in again, with data kept | `refreshTokenMaxReuse` 1 | Keel's realm rule is single use, so a stolen token ends the session. Tested: replaying a used token closes the whole session |
| Whose device it is | The owner's `sub` is stored in the encrypted database. The first sign-in after this update becomes the owner | Work it out from stored conversations | Cloak is unreleased; existing installs are development devices |
| Another account signs in | Refuse, end that one new sign-in (Keycloak's logout endpoint), and explain | Wipe and switch | The wipe is H5's |
| Keycloak's browser session | Every sign-in uses a private browser session (`prefersEphemeralSession`, in the pinned AppAuth 1.7.6), so it always asks for credentials | Shared session; `prompt=login` after a refusal | A shared session can sign in with no password: someone holding the phone could tap Sign in and get past the lock. It would also pick the refused account again |
| Sign-in ends with a chat open | The sign-in screen covers the conversations; they stay in memory, so the same account returns to the same chat and draft | Rebuild the screens; save drafts to disk | Never lose what the user was writing; no new stored data |
| Reinstalled app | A saved sign-in with no matching owner in the database is discarded | Trust it | Keychain items outlive an uninstalled app |

Exact text:

| Where | Text |
|---|---|
| Lock screen | Title "Cloak is locked", button "Unlock" |
| Face ID reason (`NSFaceIDUsageDescription` and the prompt) | "Unlock Cloak to read your messages." |
| Sign-in ended | "Your sign-in has ended. Sign in again to carry on. Your messages are still on this iPhone." |
| Another account | "This iPhone has another account's messages. Sign in with that account. To use a different one, delete Cloak first, which removes the messages and keys on this iPhone." |
| Lookup refused after renewal | "Cloak couldn't confirm your sign-in. Try again in a moment." |

## Component map
- **app** — `Foundation/Auth` (session component, Keychain storage, renewal and ending a sign-in through `KeycloakTokenClient`), an app lock
  unit and lock screen, `Feature/Conversation/RootView.swift` (which screen to show), the four HTTP clients' callers and
  the chat connection (renew after a 401), `Info.plist` / `project.yml` (Face ID reason).
- **iam** — `offlineSessionIdleTimeout` stated in the realm; README client table.
- **server, db, queue, obs** — unchanged.

## End-to-end flow
1. **First sign-in:** Keycloak page → tokens → owner check → saved → key setup → conversations, already unlocked.
2. **Later launch:** lock screen with the Face ID prompt → unlock → saved sign-in restored → conversations from the local
   store at once; the token is renewed when a request first needs it.
3. **Return from the background:** content was covered on leaving. Under 60 s, the cover lifts. At 60 s or more, unlock,
   then the same screen as before, draft included.
4. **A request:** ask the session for a token → renew first if it is about to expire → send → on 401, renew once and
   retry once.
5. **Keycloak rejects the renewal (`invalid_grant`):** delete the saved sign-in → sign-in screen, over the covered
   conversations, with the ended text → after signing in with the same account, the same screen and draft as before.

## Component detail
- **Cover:** hides everything, including sheets and the keyboard, whenever the scene is not active, so the app switcher
  shows no content. The system's own Face ID and sign-in prompts also make the scene inactive; that must not start a new
  lock or a second prompt.
- **While locked:** the screens underneath keep their state but cannot be tapped and are hidden from VoiceOver.
- **Prompting:** one automatic prompt each time the lock appears; after a cancel or failure, only the Unlock button
  prompts. If the user has denied Face ID for Cloak, iOS offers the passcode.
- **Passcode removed later:** when the lock is due and the iPhone has no passcode, a launch deletes the saved sign-in and
  shows sign-in; a running app carries on unlocked and deletes the saved copy.
- **Passcode added later:** the lock applies from the next time it is due; the sign-in is saved at its next renewal.
- **Saving:** a renewed token is saved before it is used. If saving fails, the running app carries on with it in memory,
  the outdated saved copy is deleted, and the failure is logged by kind.
- **Reading:** if the Keychain cannot be read, the app shows sign-in and leaves the saved item alone.
- **Key setup:** unchanged for the user. A restored sign-in goes through the same registration check, which needs no
  network once the device is registered.

## Error handling & resilience

| Failure | Behaviour |
|---------|-----------|
| Face ID fails or is cancelled | Still locked; Unlock button |
| Offline, or Keycloak down, timing out, 429 or 5xx during renewal | Stay signed in; the request fails with its offline or unavailable text; the next request tries again |
| Keycloak rejects the renewal | Sign-in ended: sign-in screen, data kept |
| 401 with a freshly renewed token | That request fails; stay signed in |
| Renewal reply lost | The next renewal is rejected, so the sign-in ends; data kept |
| Ending a refused account's sign-in fails | Logged; the tokens are dropped anyway |

## Privacy & security gate

| Data | Where | Justification |
|------|-------|---------------|
| Renewal token, access token | Keychain, this device only | Restores the sign-in; never in backups, view state or logs |
| Owner's `sub` | SQLCipher database | Keeps one account's messages from another |
| Renewal outcome (case, error domain and code) | app log | Diagnosis; no token, `sub` or response body |

**Threat model:** protects against someone holding the unlocked iPhone, and against tokens leaving through backups. It
does not protect a compromised device, or against someone who knows the passcode. A lost iPhone's sign-in lasts until it
is revoked in Keycloak's admin console or goes 30 days unused.

## Testing
- **Automated (app):** every delta scenario, tagged `spec:<capability>/<scenario-slug>`, with a fake authenticator, clock,
  token storage and token endpoint; concurrent requests cause one renewal; no token reaches the log.
- **Automated (iam, in the server's Keycloak tests):** `cloak-ios` gets an offline sign-in for `cloak-api`; its session
  outlives the SSO idle limit setting (30 days read from the realm); a used renewal token is rejected.
- **Manual acceptance** (Simulator, with its simulated Face ID): sign in, relaunch, unlock;
  leave for 30 s and for 70 s; check the app switcher shows no content, with a chat and the keyboard open; airplane mode,
  relaunch, read history; wait 6 minutes and look someone up; end the session in Keycloak's console, then look someone up,
  sign in again and find the chat, draft and messages still there; check each sign-in asks for credentials; sign in as another user and be refused.

## Open risks & deferred

| Item | Owner feature |
|------|-------------|
| Not tried on a real iPhone: the local stack is reachable only from the Simulator, and Staging and Release have no servers yet | First environment a phone can reach |
| There is no sign-out button. Until now closing the app did that; after this change only deleting Cloak or 30 days away does | H5 (next) |
| A chat left open while the phone sleeps may lose its connection and ask to be reopened, as today | Feature 4 |
| Server answers 401 when it cannot reach Keycloak | H2 |
| Push while locked needs the sign-in and keys in the background | Feature 7 |

## Builder's discretion
- Names and shapes of the session, storage, lock and clock types; the seam for the token endpoint.
- How the cover is drawn, as long as it hides sheets and the keyboard.
- How early to renew before expiry (suggested 30 s), and how the refused chat handshake is told apart from other drops.
- The lock screen's layout, following `docs/DESIGN_SYSTEM.md` and `ErrorStateView`.

## Amendments

| Date | Version | Change |
|------|---------|--------|
| 2026-12-24 | 1.1 | From the whole-branch review. Refusing an account ends only that new sign-in, through Keycloak's logout endpoint: its revocation endpoint ends every saved sign-in of that user (tested on 26.0.8). Signing in again fetches missed messages and reconnects an open chat (new scenario "Signing in again catches up"). Renewal and ending a sign-in go through a small `KeycloakTokenClient`, not AppAuth, which has no revocation. |
