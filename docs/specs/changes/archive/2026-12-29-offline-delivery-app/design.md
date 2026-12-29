# Offline delivery (app) — Design

- **Status:** Approved 2026-12-29; amendment 1.1 approved 2026-12-30, 1.2 follows from that decision
- **Version:** 1.2
- **Date:** 2026-12-29
- **Branch:** `feature/2026-12-29-offline-delivery-app`
- **Roadmap feature:** 4 (Offline delivery), part 2 of 2 (docs/specs/roadmap.md)
- **Builds on:** `changes/archive/2026-12-26-reliable-delivery` (the server half), `changes/archive/2026-12-24-contact-key-change`
- **Capabilities:** modified `messaging`, `message-history`
- **Contracts:** `docs/contracts/slice3-message-envelope.md` 1.6 (receipts come in the order of the frames) and 1.7 (the
  server closes with 4503 while it cannot store messages);
  `docs/contracts/slice2-prekey-bundle.md` 1.1 (503 while the database cannot answer). The app starts to use `docs/contracts/feature4-saved-messages.md` (1.2) and
  `messagesExpiredAt` in `docs/contracts/slice3-message-history.md` (1.4)

## Why
A message written on a bad connection should go out by itself or clearly say that it did not, and one sent to you should
appear without reopening anything, once. Today each open chat connects once: when that connection drops, every message
still being sent fails until the chat is reopened, and the conversation list hears nothing live. Part 1 made the server
safe for messages sent again; no app uses that yet.

## What changes
- One connection for the whole app, which comes back by itself while Cloak is open — see
  [`specs/messaging/spec.md`](specs/messaging/spec.md)
- Messages wait on the iPhone until they can go out, are tried again, and can be sent again by the user
- A text that is too long for one frame cannot be sent
- The conversation list and the open chat update live — see [`specs/message-history/spec.md`](specs/message-history/spec.md)
- A second copy of a stored message is skipped before decrypting
- The app confirms the messages it has saved, so the server deletes its copies
- The app says when messages for the user expired on the server

## Goals / Non-goals / Anti-goals
- **Goals:** no message is lost or stuck at "Sending…"; every message shows its true state; a message shows once however
  often it arrives; the user never has to reopen anything to reconnect.
- **Non-goals:** sending or receiving while Cloak is closed (push is Feature 7; iOS gives only a short time after leaving);
  the long-poll fallback (Feature 6); several devices per person (Feature 5); delivered and read marks (Feature 8);
  loading long chats in pages (H13); deleting or editing a message; the SwiftPM package split (R1).
- **Anti-goals:** a message shown twice, or as "Not sent" merely because the iPhone was offline; a confirmation for a
  message that was not saved or reported; red errors for an ordinary loss of signal; plaintext outside the encrypted
  database.

## Approaches

| Approach | Trade-off |
|---|---|
| **1. One connection and a saved queue, encrypting on each try (picked by the user)** | One receiving path, and changed keys, relaunches and reconnects need no separate case. Replaces most of the per-chat connection code; a repeated try uses another message key, which the protocol allows for |
| 2. The same, but save the encrypted message and resend that copy | Identical tries, but a saved copy is useless once the contact's keys change, so both paths are needed |
| 3. A connection per chat, each with reconnecting and retries | Smallest change, but the list needs a second connection, both receive every message and race to decrypt it, and nothing sends for a chat that is not open |

## Locked decisions

"User" marks the user's decisions; the rest were proposed to the user or are the designer's calls.

| Decision | Choice | Alternatives considered | Why |
|----------|--------|-------------------------|-----|
| What waiting costs (user) | Waiting while offline is not a try | Count time only | Being offline is not a failure |
| What offline means | No open connection to Cloak's server, whatever the cause | The iPhone has no network | A server outage should not use up tries either |
| The server is reachable but cannot store messages for now (user, 2026-12-30) | It says so when it closes the connection (close code 4503), and the app treats that as a lost connection | Count it as a try, so a minute's outage ends in "Not sent" | The user should not have to repair an outage |
| Tries (user) | Up to 5 over about a minute, with growing gaps, then "Not sent · Try again" | Try for 24 hours | The user learns soon that something is wrong |
| Gaps | A try starts at least 10, 12, 16 and 22 seconds after the one before it started | Gaps after each failure | About a minute whether tries fail at once or by the 10-second receipt timeout |
| Age limit (user) | "Not sent" 24 hours after the message was written, or last tried by hand. Time with Cloak closed counts | Only time with Cloak open | A day-old message going out by surprise is worse than being asked |
| "Try again" (user) | A fresh 5 tries and 24 hours, same id, and the message moves to the bottom with the new time | Keep its first time | The contact sees it as new instead of missing it above messages they have read |
| Automatic tries | Keep the time the message was written | New time for each try | Both phones agree, and the user did nothing new |
| Order (user) | Kept per contact: the next message goes out when the one before it has its result, and a failed one does not stop later ones | Send without waiting for receipts | One message in flight per contact keeps the order simple; contacts do not wait for each other |
| A rejected message | "Not sent" at once (user), without "Try again" | Offer it | It would only be rejected again |
| Texts too long | Send is disabled, with a line saying why | Split the text; fail after sending | The user can still shorten it |
| Length limit | 40,000 bytes of the payload before encryption (time and text as JSON) | Count characters | The frame limit is in bytes. Base64, a first message's key material and the routing fields then stay under 64 KB, with room to spare |
| Connection (user) | One, while Cloak is open, reconnecting by itself | — | Approach 1 |
| Being disconnected | A quiet "Connecting…" line after 3 seconds, in the list and the chat | Today's red "reopen to retry" errors | It is normal and mends itself |
| Confirming (user) | Every saved message, and those that can never be opened once the user was told | — | The server's copy helps nobody by then |
| Earlier history (user) | Confirmed once, before an expiry notice can first show | Show the notice at once | The server may have expired messages the app already has |
| Decrypting and saving | One transaction: the session's new state, the message and its confirmation are saved together or not at all | Decrypt, then save, as today | Today a failed save or a crash in between spends the key and loses the message; its server copy would then be confirmed as unopenable and deleted |
| When the user counts as told about an unopened message | When the count was on an unlocked screen in front, in the list or in the chat it concerns | When it is recorded; when the user dismisses it | The confirmation deletes the last copy, so it must not happen behind the lock; a button would be a chore |
| Expiry notice | "Some messages sent to you weren't delivered within 30 days and were deleted.", once per expiry time | Name the senders | The server keeps no list |

## Component map
- **app** — a connection keeper, a persisted outgoing queue, one receiver for live and fetched messages, a confirmation
  queue, and the screens' new states. `ChatConnection`, `ChatConnections`, `SendQueue`, `UnfinishedMessages` and
  `ReceiptTracker` are replaced or absorbed; `KeyChangeRecovery` and `SessionSetup` serve the queue.
- **server** — says when it cannot store a message (close code 4503) or hand out keys (503) for now; shorter waits for the
  database, and one rule for what counts as an outage, shared with the Kafka consumer.
- **db, queue, iam, obs** — unchanged.

## End-to-end flow
1. Alice writes to Bob in a tunnel. The message is saved as waiting and shows "Waiting to send".
2. Her signal returns. Cloak connects, fetches what she missed, and sends her waiting messages, each contact's in order.
3. The server answers "accepted" and the message shows "Sent". With no answer within 10 seconds it is tried again with the
   same id; the server keeps one copy.
4. Bob has his conversation list open. His one connection receives the message; Cloak finds that its id is not stored,
   decrypts it, saves it together with its confirmation, and the list updates.
5. Cloak sends the confirmation and the server deletes its copy.
6. If the same message arrives again, its id is stored, so it is not decrypted; it is confirmed again.

## Component detail
- **When the connection is open:** from the moment messaging is set up, while Cloak is in the foreground. The app lock
  does not close it; nothing it receives shows until the unlock. In the background, messages already being tried get
  their result in the background time iOS grants, as today; then the connection closes. Sign-out ends it for good.
- **Reconnecting:** backoff from 1 to 30 seconds with jitter; at once when the network returns, Cloak comes to the front,
  the user signs in again or pulls the list down. A 401 renews the token and connects once more, as today.
- **A silent connection:** a network change can leave a connection that looks open. It is checked with a ping every 30
  seconds and after a missed receipt; no answer within 5 seconds means it is lost.
- **What counts as a try:** a missed receipt on a connection that answers its check; a connection the server closes while
  the message is unanswered, unless it says that it cannot store messages for now; a failed key fetch, unless the server answers 503, or a failed
  encryption, while connected. A missed receipt on a connection that turns out to be
  lost does not count. The number of tries is stored, so a relaunch does not reset it.
- **Changed keys:** a refusal is not a failed try. The new keys are fetched once and the message goes out again; a refusal
  straight after that makes it "Not sent", with "Try again". A failed fetch is a failed try, unless the server answers 503,
  and is repeated.
- **Keys during an outage:** when the server answers a key fetch with 503, the message waits and no try is used. The fetch is
  repeated after 1, 2, 4, 8, 16 and then every 30 seconds, with the backoff's jitter.
- **A session nobody answered:** libsignal refuses to encrypt on a session that the contact has never answered once it is 30
  days old. Such a session counts as none, so the app fetches a bundle and starts a new one.
- **Late answers:** "accepted" turns a message to "Sent" whatever it shows, and stops further tries. If it answers a try
  from before "Try again", the contact keeps the first time while the sender shows the new one: accepted by the user.
- **Upgrading:** messages left `sending` by the earlier build join the queue under the same 24-hour rule. Failed ones
  show "Not sent · Try again". One stored text over the limit shows "Not sent" without it.
- **Receiving:** live and fetched messages go through one serial path: check the id, decrypt, save, queue the
  confirmation. The last three are one transaction: libsignal works on a staging store, as `SignalKeyStore.replaceSession`
  already does, and its result is written with the message. So a message is never decrypted without being saved.
- **When the iPhone's storage fails:** a failed read or write, also inside libsignal's stores, never counts as "cannot be
  opened". Nothing changes, the cursor stays, and the fetch is repeated with the reconnect backoff until it works. A live
  message that hit the failure comes back with that fetch; later live messages are still tried. The list says "Couldn't
  save new messages on this iPhone. Cloak will keep trying." until it works.
- **Fetching:** after every connect, and once more about 4 seconds later because of the server's settle window. A failed
  fetch is repeated with the same backoff, showing "Connecting…" meanwhile.
- **Messages that cannot be opened:** the id is recorded in the database until the user was told, in the chat or the list,
  and confirmed only then. Told means that the count was on screen, unlocked and in front, in either place; what the
  chat has told, the list does not repeat. The line stays until the user leaves that screen. A second copy is tried, because it may be a new one made for the right keys, but is not counted
  twice. Records are deleted after 30 days.
- **Confirming:** up to 200 ids a request, shortly after saving, with backoff while connected. A 400 can never succeed: it
  is logged, and those confirmations are dropped (the copies expire).
- **New device keys:** storing a new identity deletes all queued confirmations in the same transaction. Sign-out deletes the
  whole database, so they go with it.
- **Expiry notice:** the last time told is stored. An install that already holds received messages first confirms them all
  and takes the time given by the next fetch as already told, because it can be about messages the app has. The time is
  read with and without fractional seconds.
- **Screens:** the notice and the count of unopened messages show in the conversation list; the count also in the chat it
  concerns. Every waiting and unsent message shows its label; "Sent" stays on the latest one only. "Try again" is a button
  of at least 44 × 44 pt with a VoiceOver label. New strings are localizable resources.

## Error handling & resilience

| Failure | Behaviour |
|---------|-----------|
| No network, or the server is down | Messages wait; "Connecting…"; no try is used |
| No receipt | Tried again with the same id; "Not sent · Try again" after 5 tries |
| The server closes the connection on a message | Counts as a try, so one message cannot hold up the rest for long |
| The server is reachable but cannot store messages for now | It closes with 4503. Messages wait and no try is used; reconnecting waits longer each time, up to 30 seconds. Keys it cannot hand out for now (503) are asked for again in the same way |
| The database answers, but so slowly that several waits in a row pass 10 seconds | Known limit: it looks like a missing receipt or a failed key fetch and costs a try |
| Cloak is closed or killed while sending | The message is still queued and goes on at the next launch |
| Saving a new outgoing message fails | "Your message couldn't be sent.", as today; the text stays in the field |
| Saving a received message fails | Nothing is changed or confirmed, and it is fetched again; the list says so meanwhile |
| A confirmation fails | Kept and repeated; the server's copy stays until then |
| The sign-in ends | Messages wait, and go on after signing in again |

## Privacy & security gate

| Data | Where | Justification |
|------|-------|---------------|
| Waiting messages, their try count and time | Encrypted database on the iPhone | The queue; the text is already stored there with the message |
| Ids to confirm, and ids that could not be opened | Encrypted database | Needed until the server has deleted its copies |
| Confirmed ids and device number | Request to the server | Justified in part 1's contract; no new field |
| When Cloak is open | Visible to the server as an open connection | It already sees open chats and each fetch of the list. Not stored |

No new cleartext field. Logs carry message ids, outcomes and error kinds only.

## Testing
- **Automated:** every scenario in the deltas, with fakes and a manual clock; the contract fixtures for confirmations; a
  first message at the length limit measured as a whole frame, with quotes, line breaks and emoji; the database upgrade
  from today's schema; a storage failure at each step of receiving, showing that the message still opens afterwards.
- **Manual acceptance** (two simulators, local stack): stop the server, send three messages, start it again and see them
  arrive in order; quit Cloak while messages wait and reopen it; leave Bob on the list and see it update; stop the server for
  good and see "Waiting to send", not "Not sent"; reinstall Bob while a message to him waits; check that the server's
  message table empties.

## Open risks & deferred

| Item | Owner feature |
|------|-------------|
| A message saved but not confirmed for 30 days is reported as expired although it is there | Accepted: needs a month without a connection right after saving |
| Messages the earlier build skipped as unopenable were not recorded, so they are not confirmed and can later cause one expiry notice | Accepted: no released apps |
| "Sent" stays on a message that expired before delivery | Feature 8 |
| Messages wait until Cloak is opened | Feature 7 |
| Real network changes (Wi-Fi to mobile) need a real iPhone | Before the first release |

## Builder's discretion
- Names and shapes of types and tables; how screens observe the store; jitter; when a batch of confirmations goes out.
- How the existing connection classes are taken apart, and in which order.
- The look of the "Connecting…" line and the list's "Not sent" mark, within `app/docs/DESIGN_SYSTEM.md`, whose status table
  is updated.
- `app/CLAUDE.md`'s "Decrypt once, persist immediately" is updated to the single transaction.
- `app/README.md` is updated, including its claim that the live path already skips a stored id.

## Amendments

| Date | Version | Change |
|------|---------|--------|
| 2026-12-30 | 1.2 | Completes the user's decision of 1.1 after the second review: a key fetch during an outage (503) uses no try either; the 30-day rule is about sessions never answered; the component map names the server |
| 2026-12-30 | 1.1 | Approved by the user after the final review: messages wait while the server cannot store them (close code 4503, contract 1.7); a session unanswered for 30 days gets new keys; the contract promises the order of receipts (1.6) |
