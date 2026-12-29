# Cloak — iOS App

The iOS client for Cloak. End-to-end encrypted messaging with on-device AI inference (Gemma 3N). No message content leaves the device unencrypted.

## Prerequisites

- Xcode 16+ (verified on 26.5) with an installed iOS 17+ simulator runtime
- `brew install xcodegen swiftlint cocoapods`
- Backend infra for manual end-to-end (`../dev.sh up` — see `../server/README.md`)

## Run locally

```bash
cd app
xcodegen generate          # regenerates Cloak.xcodeproj (git-ignored)
pod install                # fetches LibSignalClient + GRDB/SQLCipher; creates Cloak.xcworkspace
open Cloak.xcworkspace     # always open the workspace, never the bare .xcodeproj
# Cmd+R on an iOS 17+ simulator
```

> `Pods/` and `Cloak.xcworkspace` are git-ignored. Run `xcodegen generate && pod install` after
> cloning or rebasing to recreate them. `Podfile` and `Podfile.lock` are tracked.

## Configuration

Endpoints live in `Config/<configuration>.xcconfig`, one per build configuration, and reach the app through
`Info.plist` into `AppConfig` at launch:

| Configuration | Used by | `API_BASE_URL`, `OIDC_ISSUER` |
|---------------|---------|-------------------------------|
| `Debug-Local` | Run and Test (the scheme's default) | `http://localhost:8080`, `http://localhost:8081/realms/cloak` |
| `Staging` | — | empty: there is no staging environment yet |
| `Release` | Profile, Archive | empty: there is no production environment yet |

`OIDC_CLIENT_ID` is `cloak-ios` in all three. A missing or invalid value shows the "Cloak isn't set up" launch error
screen and logs the key, so a Staging or Release build stops there until its hosts are set, rather than sending a
signed-in request anywhere else. A local database that will not open shows "Local storage unavailable". URLs are
written `http:/$()/host`, because an xcconfig line ends at a double slash. Only `Debug-Local` has the ATS exception
for plain HTTP to `localhost` (`Info.plist` is preprocessed); Staging and Release are HTTPS only. The WebSocket
endpoint is `API_BASE_URL` with path `/ws`, `wss` for an `https` base and `ws` for `http` (the scheme is matched
without case, so `HTTPS` never falls back to plain `ws`). The configurations are named in `project.yml` and in the
`Podfile`'s `project` line; change both together.

**Privacy manifest:** `Cloak/PrivacyInfo.xcprivacy` is bundled with the app (`PrivacyManifestTests` reads it from
the built bundle). It declares no tracking and three kinds of collected data, each linked to the user and used only
for app functionality: the user id (the token `sub`, which the server stores against their device keys), and the
email address and name that Keycloak's sign-up page, opened from the app, asks for. Message content is end-to-end
encrypted, so the server cannot read it and it is not declared. The app's own code uses no required-reason APIs.
Update the manifest, and the App Store privacy labels, with any change that collects data or calls such an API.
SQLCipher 4.10.0 and AppAuth ship their own manifests; GRDB 6.24.1 and libsignal v0.96.2 ship none, so check
again when bumping them.

> **Bumping libsignal:** update BOTH the `tag:` in `Podfile` AND the
> `LIBSIGNAL_FFI_PREBUILD_CHECKSUM` to the SHA-256 from the matching GitHub release asset
> (`libsignal-client-ios-build-<tag>.tar.gz.sha256`). A mismatch is a hard build error.

## Onboarding and messaging

After signing in via Keycloak (OIDC-PKCE), the app runs the onboarding flow and opens the
conversation list:

1. **Login** — a Cloak-branded Keycloak login page (OIDC-PKCE). Self-registration is enabled; new users
   can create an account directly from the login screen. Closing the login sheet shows no message; any other
   failure says why: offline ("You're offline. Check your connection and try again."), Keycloak unavailable
   ("Cloak's sign-in service isn't available right now. Try again in a moment.") or anything else ("Couldn't sign
   in. Try again."). The cause is logged by case name and code, never its description. Every sign-in uses a
   private browser session, so Keycloak always asks for credentials, and asks for a long-lived sign-in
   (`offline_access`), which is saved in the device-only Keychain and restored at the next launch, behind the
   lock and without the network. The first account to sign in owns the device's data until it signs out or the app is
   deleted: any other account is refused and that one sign-in is ended in Keycloak. The refusal says "This iPhone has
   another account's messages. Sign in with that account. To use a different one, sign out of that account first or
   delete Cloak. Both remove the messages and keys on this iPhone." A saved sign-in that does not match the owner
   (after a reinstall, say) is deleted. While the app runs, every request and the connection to the server get their
   access token from one `SignInSession`, which renews it shortly before it expires; if the server still answers 401,
   the token is renewed and the request or connection is tried once more. If
   Keycloak rejects a renewal, the sign-in has ended: the saved copy is deleted and the sign-in screen covers the open
   screens and says so. Messages, keys and an unsent draft are kept, and signing in with the same account returns to
   the same screen. It then connects again, fetches missed messages and sends the waiting ones.
2. **"Setting up secure keys…"** — the app generates a libsignal device-key bundle entirely on-device
   (identity key pair, signed prekey, 100 one-time prekeys). The public bundle is published to the server
   via `PUT /v1/keys`. **Private keys never leave the device**; they are stored in the
   SQLCipher-encrypted on-device database (GRDB + SQLCipher, passphrase held in the iOS Keychain).
   After setup the key store is reloaded from that database; if the stored keys are missing or cannot be read,
   the app shows "Encryption keys unavailable" (restart the app) rather than a blank screen.
3. **Conversation list** — renders from local encrypted history (last message + timestamp per
   conversation), so it appears **before any network call**, and follows
   what arrives and what is sent while it is open. Tapping a row opens that thread. A first conversation
   is started by resolving a peer handle (email or username) to a `ResolvedRecipient` via
   `GET /v1/users/lookup`. A row whose latest message was not sent says "Not sent: " and the message, with a red
   symbol. Above the conversations, or above the empty state, the list says when messages expired on the server
   ("Some messages sent to you weren't delivered within 30 days and were deleted.") and, once, after a reinstall or
   signing out and in again, that messages from before the sign-in on this iPhone can't be shown. Under the
   conversations it says how many messages couldn't be opened, that new messages can't be saved on this iPhone, and
   "Connecting…" (**Notices** and **Connection**, below).
4. **Chat thread** — restores its history from local storage on open, then sends/receives live.
   On the first send to a new peer, the app fetches their pre-key bundle (`GET /v1/keys/{sub}`) and
   runs PQXDH (X3DH + ML-KEM-1024) to establish a session. It does so again when the contact has never answered a
   session and it is 30 days old, because libsignal refuses to send with it from then on. The first message is a
   `PreKeySignalMessage`, as is every one until the contact answers; every message steps the Double Ratchet (forward
   secrecy).
   Each message's plaintext is `{ sentAt, text }`, encrypted as the Signal payload — the send
   timestamp never travels as cleartext metadata. The thread sorts and inserts by that
   sender-authoritative `sentAt`, so a late-arriving message lands at its correct position rather
   than being appended.
   When the contact's identity key is replaced by one not seen before, the chat shows a centred notice at the time it
   was noticed. The change is stored with the new key (`KeyChangeLog`), and an open chat reads the changes again after
   a received message is saved, when sending replaces the key, and after a fetch of missed messages.
   The chat scrolls to its last row whenever rows are added or another row becomes the last, and, if it was at its end,
   when "Try again" appears under the last one. SwiftUI drops a scroll asked for during another, so rows added meanwhile
   are scrolled to when that one has ended. Every row is drawn, not only the visible ones: a lazy stack guesses heights, and a message taller than the screen made the scroll miss the end, or hang the app with VoiceOver on.
   Messages are grouped under centred day separators ("Today", "Yesterday", weekday, then date). Each
   bubble shows its time inside, on its own line beneath the text, right-aligned; the Sent mark + label joins it
   only on the latest outgoing message, and a "Waiting to send", "Sending…" or "Not sent" mark + label on every message
   in that state. At large text sizes the label goes under the time. All
   libsignal operations share one lock, so backlog sync, live receive and sending never race on a session.

**Connection.** `Messaging` runs one connection for the whole app (`ServerConnection`), whichever screen shows, and
tells the screens what happens through `MessageEvents`. It connects when the app comes to the front. A lost connection,
or a failed attempt, is followed by another by itself after 1, 2, 4, 8, 16 and then 30 seconds, each up to a fifth
shorter at random (the waits start again at 1 second only after a connection has lasted 30 seconds); at once when the
network returns, the app comes to the front, the user signs in again or pulls the list down. It pings the server every 30 seconds, after a missed receipt, and at once when the network returns while the
connection is open, because that may have been made over the network that is gone; without an answer within 5 seconds the
connection counts as lost. If it is lost during the check on the network's return, the app connects again at once, once
for each return. The app lock does not close it. In the background it closes once the messages being tried
have their answer, or stays open when the time iOS grants ends first, and iOS then suspends the app. After 3 seconds
without a connection, or of fetches that cannot reach the server, the list and an open chat show "Connecting…".
VoiceOver says it once per outage, on the screen in front.

**Sending.** A new message is saved in the outgoing queue before anything else, so leaving the chat or the app does not
lose it. If it can't be saved, the chat says "Your message couldn't be sent." and the text stays in the field.
`OutgoingQueue` sends over the one connection. A message stays in its queue in the encrypted database until it has a
result, and goes on after a relaunch. Each contact's messages go out one at a time, in order (`OutgoingLane`), and no
contact waits for another. A message ends in one of these ways:

- **Sent:** the server's receipt says "accepted". That counts whenever it comes, also for a message already marked not
  sent.
- **Not sent, with "Try again":** 5 tries failed, or 24 hours passed since it was written or last tried again by hand,
  time with Cloak closed included; or the server refused it for changed keys although the new ones had been fetched
  over the same connection.
  "Try again" sends it with the same id, 5 new tries and 24 new hours, and moves it to the end of the chat with the new
  time.
- **Not sent, without it:** the server rejected it, or it is too long.

A try fails when no receipt comes within 10 seconds, when the server closes the connection on the message, or when the
message cannot be made ready or written: the contact's keys could not be fetched (10 seconds without an answer is a
failure too), the session could not be read or used, or writing to a connection that still works failed. While the app
keeps running, the second to fifth tries start at least 10, 12, 16 and 22 seconds after the one before started, so 5
tries take about a minute. The number of failed tries is stored, the wait is not: after a relaunch the next try starts as
soon as the app is connected. Four things use up no try:

- **No connection.** The message waits ("Waiting to send"), and so do those behind it. A try that failed on a connection
  that turns out to be lost does not count either. A server that cannot store messages for now closes with code 4503,
  which counts as a lost connection, not as closed on the message; the 24 hours still apply.
- **Keys the server cannot hand out for now.** When it answers a key fetch with 503, for a first message or after
  changed keys, the contact's messages wait ("Waiting to send") and the keys are asked for again after 1, 2, 4, 8, 16
  and then every 30 seconds, each up to a fifth shorter at random; at once with a new connection, a new sign-in or
  "Try again". The waits start again at 1 second after a fetch that succeeded. Any other failed fetch is a failed try,
  and the 24 hours still apply.
- **An ended sign-in.** When the keys cannot be fetched because of it, the contact's messages wait until the user has
  signed in again or a new connection opens.
- **Changed keys.** When the server refuses a message because the contact has new keys, or the stored key is not the
  session's, the app fetches the new keys, starts a new session and sends the message again with the same id, once for
  each connection.

Its time and text together may be 40,000 bytes before encryption (`MessageContent.maximumSize`), so that every frame
stays under the server's 64 KB. Over that, Send is disabled and a line says why (`Composer`), which
VoiceOver says when it appears.

**App lock.** Cloak locks when it launches with a saved sign-in, and after 60 seconds or more in the background;
Face ID, Touch ID or the iPhone's passcode opens it. `AppLock` decides, and `SceneCover` keeps an opaque window over
everything, sheets and keyboard included, while the app is locked or not active, so the app switcher shows only the
logo. On an iPhone with no passcode the app does not lock and the sign-in is not saved. `SessionModel` decides which
screen shows, and nothing shows until the saved sign-in has been read.

**Sign out.** The gear at the top right of the conversation list opens a menu with **Sign Out**, which asks first. It
deletes everything Cloak holds on this iPhone (messages, keys, the device's owner, the saved sign-in, the web cache and
cookies) and ends this iPhone's sign-in only. It works offline, drops messages still waiting to be sent, and any
account can sign in afterwards. `SignOut` does it in this order:

1. The database key is deleted from the Keychain, which makes the database unreadable. This is the only step that can
   fail the sign-out: the app then says "Couldn't sign out", and the user is still signed in with nothing deleted.
2. The sign-in is deleted and the running session emptied. Keycloak's logout endpoint is told once, in background time,
   with no retry, so after an offline sign-out Keycloak keeps the sign-in until it lapses (30 days).
3. `Messaging` ends for good: the connection closes, and nothing is sent, fetched, confirmed or stored any more.
4. The database is closed and its files are deleted, then the web cache and cookies are emptied.

A later failure is logged and does not stop the sign-out. `AppStartup` then replaces the whole `AppGraph`, so every
app object and screen is new and nothing in memory carries over to the next account. If files are left without their
key, because the app stopped part-way or they could not be deleted, the next database open deletes them (below); if
that fails too, the app shows "Local storage unavailable" and the next launch tries again. A launch that finds no key
also empties the web cache and cookies. A saved sign-in left behind matches no owner, so the next launch deletes it.

Because a sign-out can close the database while other work still holds it, two rules apply:

- Read the database with `readUnlessClosed`, never `read` (SwiftLint's `database_read`), because GRDB's `read` crashes
  on a closed queue.
- Leave GRDB's `automaticMemoryManagement` off, because in GRDB 6.24.1 its clean-up on a memory warning or in the
  background crashes on a closed queue.

The same database also holds what offline delivery needs: the confirmations owed to the server
(`pending_confirmation`), the messages that cannot be opened (`unopened_message`), the time messages last expired on the
server (`expiry`) and the outgoing queue (columns of `message`, which only the queue uses). The first opening with
these tables notes every message already received as history still to be confirmed, and queues any left at "Sending…",
which are then sent, or marked not sent once they are 24 hours old.

**Receiving.** Local encrypted history (GRDB `message` table in the same SQLCipher database as the keys) is
**authoritative** for what a device has seen: Double-Ratchet decryption is destructive, so a message
can only ever be decrypted once, and the server deletes its copy when the app has confirmed it. `BacklogSync` pulls
`GET /v1/messages` from the device's stored high-water mark, whenever `SyncScheduler` says so: when the connection
opens, 4 seconds later because the server withholds the newest messages for 3, with backoff after a failure, when a live
message could not be saved, when the conversation list is pulled down and when the user signs
in again. It and the live connection hand every message to one `MessageReceiver`, which works in **one transaction**: it
looks for the `messageId`, decrypts, saves the message and queues its confirmation. libsignal reads and writes through
that transaction too (`TransactionKeyStore`), so a message is never decrypted without being saved. A message already in
local history is skipped before the decrypt, because the server delivers at least once, and
decrypting one twice is impossible; it is confirmed again. A message that can never be opened (invalid base64, a failed decrypt, or malformed
plaintext — e.g. sealed to a since-replaced identity) changes nothing but is recorded in `unopened_message`, and the
high-water mark moves past it, so it cannot wedge the messages behind it. A failure of this iPhone's store, also inside
libsignal's stores, is never taken for such a message: everything is rolled back, the mark stays, and the next sync, which
follows by itself, fetches the message again and opens it. From the first such failure, live or in a sync, until a sync
completes, the list says "Couldn't save new messages on this iPhone. Cloak will keep trying."

**Confirming.** `ConfirmationSender` tells the server which messages it may delete (`POST /v1/messages/saved`), up to 200
ids a request, a second after one was queued or as soon as the connection opens, and with backoff after a failure. A
confirmation is queued only with a saved message, or once the user was told of one that cannot be opened. Confirmations
the server calls invalid (400) are logged and dropped; those copies expire. New device keys delete all that are queued.

**Notices.** Telling the user that messages couldn't be opened lets the server delete its last copies, so `NoticeTelling`
decides what counts as told: the notice's end was in sight for a whole second without a break, on the screen in front,
with nothing over it, neither the lock nor an alert. The count shows in the list, and in the chat for the
contact's own messages, wherever it is seen first. Left before the second is over, it shows again wherever the user looks
next; once told, it stays until they leave that screen and is not repeated. A message that joins the count
gets a second of its own. The expiry notice follows the same rule, in the list only: it scrolls with the
conversations, so it has to be scrolled into view, and it shows once for each expiry time. VoiceOver says the count when
it appears and when it rises. Records of messages that couldn't be opened are kept 30 days: older ones are deleted once
per launch, after the list's first telling or once it has nothing to tell. The lines under the list or the chat take at most 60% of the
height and scroll beyond that, the count first (`ListWithLinesView`).

The first sync of a new database (a new install, or after signing out) that reaches the end of the backlog settles
whether the server left out messages made for this device's earlier keys. If it did, the list says so until the app is
closed, beside any error, and never again for that database; that is stored next to the mark (`GRDBBacklogCursor`). An
updated install that already has a mark is not told.

A completed sync also saves `messagesExpiredAt`, the time the server last deleted a message that was never delivered
(`ExpiryStore`), and the expiry notice shows for a time later than the last one told. An install that already held
received messages takes the time of its first sync after they were all confirmed as already told, since it can be about
messages the app has.

Every client decodes the server's `{data, errors, traceId}` envelope through one type,
`WrappedResponse` (`Foundation/Network`). A failed request throws `HTTPStatusError`, carrying the
status, the envelope's error codes and its `traceId`, and the client logs it under a fixed operation
name (`keys.fetchBundle`, `users.lookup`, …), never its URL, which can hold a `sub` or a handle. A
store that falls back on a failed read or write (the backlog mark, the registration flag, an
identity load) logs the failure first, and so do the paths that drop or retry without failing: an
inbound frame that is neither an envelope nor a receipt (one whose `type` is not a string counts as neither) and a
received message that cannot be opened. Logs go through `os.Logger`
(`Log.logger(category:)`) and carry codes and ids only: `Log.kind(of:)` gives the server's status, codes and
`traceId`, an SQLite or URL error code, a decoding error's case, or else the error's type name, never its description,
which can hold SQL or payload.
Filter them in Console by subsystem `com.cloak.app`, the bundle id.
Screens follow the same rule: a failure shows fixed text for what failed (a history read, a send, saving new
messages, an unreadable message, a lookup), and the error behind it is logged with `Log.kind(of:)`; an error's
description never reaches the screen. A lookup failure also says why: offline (no network), a sign-in that
could not be confirmed (401 again after the token was renewed), or the server or Keycloak unavailable (5xx, 429, or
unreachable or timed out while online); the client maps every failure to `UserLookupError`, and a renewal that fails
throws `RenewalError`, so no HTTP or URL error reaches the screen.

Key generation uses [LibSignalClient](https://github.com/signalapp/libsignal) (CocoaPods, prebuilt FFI
binary). The on-device database is encrypted via GRDB/SQLCipher; the passphrase is a 32-byte random
secret stored in the iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`). A database file whose key is
no longer in the Keychain can never be read again, so the next launch deletes it and starts an empty one; any other
Keychain failure deletes nothing and shows the storage error screen.

Registration runs until the device is marked registered, then not again until a sign-out deletes the database. Its
identity key, signed prekey and Kyber prekey are generated once: if setup fails or the app is force-quit before the
device is marked registered, including when the publish succeeded but saving the flag failed, the next attempt
publishes the same stored identity again rather than a new one. Each publish carries 100 newly generated one-time
prekeys with ids never used before (a counter in the encrypted store), because the server may already have handed out
the earlier ones; the device keeps the earlier private prekeys so a first message sent with one still decrypts. The
server replaces the device's earlier bundle. If the registration flag or the stored keys cannot be read, setup stops
with a retry and generates nothing.

**Sign in** with a seeded local user — `alice` or `bob`, password `dev-local-only` (see `../iam/README.md`) —
or self-register a new account via the branded login page. Use the iOS **Simulator** so `localhost`
reaches your local server.

> If `xcodebuild` can't find Xcode (CLT is the default toolchain), prefix commands with
> `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` or run `sudo xcode-select -s` once.

## Test

```bash
cd app
xcodegen generate && pod install
SIM="iPhone 17" ./scripts/coverage.sh   # Swift Testing + coverage; fails below 90%
```

Tests run against a **mocked** `MessageTransport` — no backend required. `NoticeScreenTests` reads the real screens'
text from their pixels with Vision, because the views themselves are outside the coverage gate. SwiftLint runs as a
build phase and fails on violations. The coverage gate counts the app's own sources, excluding pure views, the app
entry, and platform-edge adapters (the real WebSocket, the network path monitor, AppAuth and LocalAuthentication,
verified by manual E2E).

## Architecture

Today one XcodeGen target (`Cloak/`, with `Feature/` and `Foundation/` folders) plus `CloakTests`, SwiftUI +
`@Observable`, GRDB + SQLCipher encrypted-at-rest storage, libsignal and GRDB through CocoaPods, and a mock-based
(no-backend) test suite. Keel's `keel-ios` skills are the architecture guide; they load on their own when Claude edits
this folder. Splitting into Keel's layered SwiftPM packages (App → Feature → Data → Foundation, compile-enforced) is
on the roadmap. `CLAUDE.md` adds Cloak's encryption, transport and on-device AI boundaries; the visual language is in
[`docs/DESIGN_SYSTEM.md`](docs/DESIGN_SYSTEM.md).
