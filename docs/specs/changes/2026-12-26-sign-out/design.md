# Sign-out — Design

- **Status:** Approved 2026-12-26
- **Version:** 1.0
- **Date:** 2026-12-26
- **Branch:** `feature/2026-12-26-sign-out`
- **Roadmap feature:** H5 (its minimum app version part moves to a new row, H10)
- **Builds on:** `changes/archive/2026-12-24-app-lock`, `changes/archive/2026-12-24-contact-key-change`
- **Capabilities:** modified `sign-in-session`, `onboarding`, `message-history`
- **Contracts:** none (Keycloak's logout endpoint is a standard and already in use; the server is unchanged)

## Why
Since the app lock, Cloak stays signed in for as long as it is used. Nothing in the app ends that or removes the messages
and keys; deleting the app is the only way, and also the only way to use another account. Signing out will be rare, so it
sits out of the way and asks first.

## What changes
- The conversation list gets a settings menu with Sign Out — see
  [`specs/sign-in-session/spec.md`](specs/sign-in-session/spec.md)
- Signing out deletes everything Cloak holds on this iPhone and ends this iPhone's sign-in only
- Any account can sign in afterwards
- The message shown to a refused account mentions signing out
- At launch, a database whose key is gone is deleted instead of blocking the app — see
  [`specs/onboarding/spec.md`](specs/onboarding/spec.md)
- The one line about earlier messages also shows after signing out and in again — see
  [`specs/message-history/spec.md`](specs/message-history/spec.md)

## Goals / Non-goals / Anti-goals
- **Goals:** after signing out, nothing of the account can be read from this iPhone; it works offline; it cannot happen by
  accident.
- **Non-goals:** any other setting; keeping or exporting messages; signing out other devices; telling the server or
  contacts; signing out from the lock screen or the sign-in screen; deleting the account; the minimum app version (H10).
- **Anti-goals:** saying the user is signed out while their messages can still be read; an old screen, connection or
  renewal writing into the next account's data; a sign-out that stops half-way and leaves an app that cannot open.

## Approaches

| Approach | Trade-off |
|---|---|
| **A. Delete the whole database and its key (picked by the user)** | Nothing can be missed, including tables added later, and leftovers cannot be read. The app has to rebuild its main objects |
| B. Empty each table | Smaller, and all or nothing. One table missing from the list leaves private data behind |

## Locked decisions

| Decision | Choice | Alternatives considered | Why |
|----------|--------|-------------------------|-----|
| Where (picked by the user) | A gear at the top right of the conversation list, right of the new conversation button. It opens a menu; Sign Out is last and red | A settings screen | More options come later, above it |
| Confirmation (picked by the user) | An alert that says what is lost | Face ID as well | The app is already unlocked |
| What is kept | Nothing | Keep messages for the same account | As Signal does; the next user may be someone else |
| Order | The database key first, then everything else | Files first | Deleting the key is one step that makes all the data unreadable. If it fails nothing has changed, and the user stays signed in |
| Stopped part-way | A database file with no key in the Keychain is deleted at launch | A "sign-out started" marker | The missing key is the marker. Such a file can never be read again, whatever the cause |
| Offline | Signs out anyway; Keycloak is told once, with no retry | Refuse; keep the token to retry | The user wants the data gone now. Without its token the sign-in cannot be used, and it lapses within 30 days |
| Messages still sending | Not waited for | Wait up to 10 s | The user has been told that messages are deleted |
| Messages that arrive while signed out | Accepted by the server and never readable, as after a reinstall | Remove the device's keys from the server | Needs a server change; a phone that is lost or off has the same result. H9's notice tells contacts once new keys are used |

Exact text:

| Where | Text |
|---|---|
| Gear (VoiceOver) | "Settings" |
| Menu item | "Sign Out" |
| Alert | Title "Sign out of Cloak?", message "Your messages will be deleted from this iPhone and can't be recovered. Messages sent to you while you're signed out can't be read later.", buttons "Cancel" and "Sign Out" (red) |
| Sign-out failed | Title "Couldn't sign out", message "Your messages are still on this iPhone. Try again.", button "OK" |
| Another account (replaces today's) | "This iPhone has another account's messages. Sign in with that account. To use a different one, sign out of that account first or delete Cloak. Both remove the messages and keys on this iPhone." |

## Component map
- **app** — the menu and alert in `ConversationListView`; a sign-out step beside `AppGraph` and `AppStartup`, which then
  build a new graph; `SignInSession` gains signing out; `KeychainSecret` gains delete; `EncryptedDatabase` gains delete and
  the launch clean-up; `ChatConnections` can end them all; `SignInViewModel`'s text.
- **server, db, iam, queue, obs** — unchanged.

## End-to-end flow
1. Gear → Sign Out → alert → Sign Out.
2. The database key is deleted from the Keychain. If that fails, the failure alert shows and nothing has changed.
3. The saved sign-in is deleted and the running one emptied, so nothing gets a token any more.
4. Every chat connection is closed, the database is closed and its files are deleted. The web cache and cookies are emptied.
5. A new database, key and set of app objects are made, and the sign-in screen shows with no message.
6. Meanwhile, with background time, Keycloak's logout endpoint is called with this sign-in's latest renewal token.
7. The next sign-in owns the iPhone and sets up new keys. For the same account, contacts see H9's notice and the list
   shows H9's line about earlier messages.

## Component detail
- **Whole graph replaced:** the session, model, stores, messaging objects and screens are all new, so nothing in memory
  carries over. `AppGraph` is built once today because two sessions could use one renewal token twice; here the old
  session is emptied before the new one exists.
- **Late work:** a backlog sync, receipt or decryption that is still running holds the old, closed database. Its reads and
  writes fail and are logged by kind; none can reach the new one.
- **Renewal in progress:** its result must not be saved or used. Keycloak is told only once it has finished, with the new
  token, because the old one is then used up and logging out with it would leave the sign-in alive.
- **Cover:** the app switcher cover keeps working across the change: the old graph's cover is taken down and the new one's
  attached to the same scene, with no content shown in between.
- **Missing key:** only "no such item" counts. Any other Keychain error, such as before the first unlock, deletes nothing
  and shows the storage error, as today. An item that exists but cannot be decoded is an error too; today
  `KeychainSecret.load` returns `nil` for it. The same rule cleans up a database restored to a new iPhone without its key,
  unless an older version has already been launched there: that one stored a new, wrong key, and keeps the storage error.

## Error handling & resilience

| Failure | Behaviour |
|---------|-----------|
| The key cannot be deleted | Failure alert; still signed in, nothing lost |
| The saved sign-in cannot be deleted | Logged; the next launch deletes it, because it matches no owner |
| The files cannot be deleted, or the new database cannot be made | The storage error screen, which says to restart; the next launch finishes the job |
| The app is closed or killed part-way | The next launch finishes the job and shows the sign-in screen |
| Offline, or Keycloak down or slow | Signed out all the same; logged by kind |

## Privacy & security gate

| Data | Where | Justification |
|------|-------|---------------|
| — | — | No new data. Sign-out only removes it: messages, keys, sessions, contacts' keys and notices, owner, cursor, saved sign-in, web cache |

**Threat model:** protects against whoever uses the iPhone next, including someone reading its storage. It does not remove
messages from contacts' phones or ciphertext from the server. An access token already issued works for up to 5 minutes,
but the app's copies, in memory and in the saved sign-in, are deleted. If the saved sign-in cannot be deleted, its tokens
stay in the Keychain until the next launch removes them.

## Testing
- **Automated (app):** every scenario, against a real encrypted database file and the Keychain in the Simulator; a stop
  after each step, then a launch; a renewal in progress during sign-out; late writes from the old graph; no token, `sub` or
  message text in the log.
- **Automated (iam):** none new; `RealmOfflineSignInIntegrationTest` already proves that logout ends only one sign-in.
- **Manual acceptance** (two simulators, real server): cancel, then sign out; check the sign-in screen, then relaunch;
  sign in as the same user, chat both ways and check the notice; sign in as another user; sign out with the server
  and Keycloak stopped; check in Keycloak's console that only this sign-in ended.

## Open risks & deferred

| Item | Owner feature |
|------|-------------|
| Contacts are not told that someone has signed out; messages meanwhile show "Sent" and are lost | Feature 9 ("a revoked device receives nothing") |
| A chat connection the server has not noticed closing gets messages until it does | H7 |
| Minimum app version | H10 (new row) |

## Builder's discretion
- Names and shapes of the sign-out type and its seams, and how `CloakApp` observes the new graph.
- Whether steps 3 and 4 overlap, as long as nothing can save a sign-in or write a message afterwards.
- The menu's icon size and spacing, following `app/docs/DESIGN_SYSTEM.md`.

## Amendments

| Date | Version | Change |
|------|---------|--------|
