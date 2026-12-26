# Contact key changes — Design

- **Status:** Approved 2026-12-25
- **Version:** 1.4
- **Date:** 2026-12-24
- **Branch:** `feature/2026-12-24-contact-key-change`
- **Roadmap feature:** H9, new; it comes before H5 (sign-out), which gives people new keys
- **Builds on:** `changes/archive/2026-07-29-slice-3-double-ratchet-history`, `changes/archive/2026-12-24-app-lock`
- **Capabilities:** modified `messaging`, `message-history`
- **Contracts:** `docs/contracts/slice3-message-envelope.md` (1.3, compatible), `docs/contracts/slice3-message-history.md`
  (1.1, compatible)

## Why
Someone who reinstalls Cloak or gets a new iPhone gets new keys, and their existing chats then break both ways: contacts
keep encrypting to the old keys, and reject messages made with the new ones. Senders still see "Sent". The person
themselves is told every old message "couldn't be opened". Sign-out (H5) will wipe the keys, so this comes first.

## What changes
- The server refuses a message encrypted for keys the recipient no longer has, and tells the sender's app — see
  [`specs/messaging/spec.md`](specs/messaging/spec.md)
- The app then fetches the new keys and sends the message again, with nothing for the user to do
- The app accepts messages made with a contact's new keys
- The chat shows a lasting notice when a contact's keys change
- "Sent" means the server accepted the message, not only that it left the phone
- After a reinstall, one line replaces the count of old messages that cannot be opened — see
  [`specs/message-history/spec.md`](specs/message-history/spec.md)

## Goals / Non-goals / Anti-goals
- **Goals:** a chat carries on after either person's keys change; the other person is told; no message is shown as sent
  when the server refused it.
- **Non-goals:** sign-out (H5); comparing or verifying keys; approving a change before sending; recovering messages
  encrypted for the old keys; delivery receipts (Feature 8); a button to send a failed message again, automatic
  reconnection and the outbox (Feature 4); more than one device (Feature 5).
- **Anti-goals:** a key change that happens without a notice; two copies of one message; a loop of refusals; a key,
  `sub` or message text in a log.

## Approaches

| Approach | Trade-off |
|---|---|
| **1. The server checks every message (picked by the user)** | Works even when keys change while a chat is open. Needs server, database and app changes |
| 2. The app asks for the contact's keys when a chat opens | Smaller, but messages are still lost silently when keys change during a chat |
| 3. The recipient asks for a message to be sent again | Could recover messages sent while they were away. Much larger; can be added later |

## Locked decisions

| Decision | Choice | Alternatives considered | Why |
|----------|--------|-------------------------|-----|
| After a change (picked by the user) | The chat carries on, with a notice | Ask before sending | As Signal does for contacts who are not verified; Cloak has no verification yet |
| How a message names its keys | The recipient's public identity key, `toIdentityKey` | Registration id | Registration ids have 16,383 values, so an old and a new one can match and lose messages silently |
| When the field is missing | Accepted unchecked, as today | Refuse | Contracts are additive within `/v1` |
| Telling the sender | A receipt frame for every message: accepted, keys changed or rejected | A frame only for refusals | With refusals only, a lost refusal would leave "Sent" on a message that was never stored |
| No receipt within 10 s, or the connection ends first | The message shows as failed; a late "accepted" turns it to sent | Leave it sending | Wrongly failed is safer than wrongly sent |
| Leaving the chat or the app with a message unanswered | The chat's connection stays open until each message is answered or fails, using iOS background time; then it closes | Fail them on leaving | "Send, then go back" is normal. Failing it would invite the user to type it again, and a refused message would never be sent again |
| A refusal after the 10 s | The message stays failed and is not sent again | Send it again | The user has seen it fail and may have typed it again. The next message finds the new keys |
| Repeat refusal | One new key fetch per message, then failed | Keep trying | No loops; each fetch uses up a one-time prekey |
| How the server checks | Compared and stored in one transaction that locks the recipient's device row | Check first, store later | A new registration in between would otherwise slip through |
| Hiding old messages | Each stored message keeps the key it was encrypted for; the backlog skips the rest | Compare times | Exact, with no clock or transaction-order edge cases |
| Trusting a new key | Accepted when receiving, and for the one bundle fetched after a refusal, by the server or by libsignal on this phone when the stored key and the session differ (1.1); every other send still requires the stored key | Accept always | A changed key is always replaced on purpose, so it always leaves a notice |
| Second notice for one change | None: the app remembers every key seen for a contact | Notice on every replacement | An old message arriving late can briefly bring the old key back |

Exact text:

| Where | Text |
|---|---|
| Notice in the chat | "This person's security keys changed. They may have a new iPhone or have reinstalled Cloak. Messages they hadn't received won't arrive." |
| Conversation list, after a reinstall | "Messages from before you signed in on this iPhone can't be shown here." |

## Component map
- **server** — `RouteMessageUseCase` compares the key and stores it; the WebSocket handler answers with a receipt; live
  delivery and receipts share each session safely; the history query skips messages for earlier keys and reports that there were some.
- **db** — V8: `encrypted_message.recipient_identity_key BYTEA NULL`, 33 bytes when present.
- **app** — envelope and receipt frames; a sending component, split from `ChatThreadViewModel`, that waits for receipts,
  sends again and can outlive the chat screen; identity trust and seen keys in `SignalKeyStore`, the notice in local history and `ChatTimeline`, backlog text.
- **queue, iam, obs** — unchanged; the Kafka record does not carry the key.

## End-to-end flow
1. Bob reinstalls Cloak and registers new keys. The server replaces his device's identity key.
2. Alice sends a message made with her old session. It names Bob's old key; the server stores nothing and answers "keys
   changed".
3. Alice's app fetches Bob's bundle, accepts the new key, records the notice, and sends the same message again, with the
   same id. The server stores and delivers it, and answers "accepted".
4. If Bob writes first instead, Alice's app accepts his new key on receipt and records the same notice.
5. Bob's first sync skips messages for his old key and shows the one line about them.

## Contracts
- `docs/contracts/slice3-message-envelope.md` — updated (1.3), compatible: yes
- `docs/contracts/slice3-message-history.md` — updated (1.1), compatible: yes

## Component detail
- **Sending component:** it owns the connection's reader, so receipts arrive with the chat closed. A chat opened again
  while a message is still waiting shows its result when it comes; today `loadHistory` never refreshes a shown status.
  The 10 s run from the moment the frame is written; a message sent again gets a new 10 s.
- **Receipt before publishing:** the server answers "accepted" after the message is stored and before Kafka, which can
  block for 5 s (half the app's 10 s wait, because it blocks the thread that reads the connection's frames).
- **Two writers:** receipts come from the inbound thread and deliveries from the Kafka thread, and a Spring session does
  not allow both at once. Sessions are wrapped for concurrent sending where they are registered, and both writers use
  the wrapped one.
- **Trust check:** libsignal's `isTrustedIdentity` sees only "sending" or "receiving", and starting a session from a
  bundle should count as sending (confirm with a test). So the fetched key is accepted for that one call only. The new
  key, session and notice are saved together, or not at all when a signature does not verify.
- **Order:** when several messages are refused together, one key fetch serves them all, and they go out again in their
  original order, before anything sent later.
- **The notice** is stored in the encrypted database with the time it was noticed, so it survives a relaunch, and sits in
  the thread at that time. It is recorded in the same transaction that replaces the key, whichever path noticed it: an
  open chat, a backlog sync or a refusal. VoiceOver reads it as text.
- **Existing installs:** the key already stored for each contact counts as seen, so updating shows no notices.
- **The list's line** shows after the first sync on a fresh install that reaches the end of the backlog, when the server
  reports earlier messages, and not again on later launches. Messages that cannot be opened are still counted as today,
  including those stored before V8, which name no key; when both apply, both lines show.
- **Metrics:** count refused messages, with no `sub` or key.

## Error handling & resilience

| Failure | Behaviour |
|---------|-----------|
| New keys cannot be fetched (offline, server down, 404) | The message fails, with today's send error |
| Refused again after new keys | The message fails |
| The stored key and the session differ, after a tampered message or a stop between two writes | Handled like a refusal: one key fetch, one try, then the message fails |
| A late message made with the contact's old keys is opened while a refused message is being sent again | The old session returns for a moment, the message is refused a second time and fails; the next message recovers |
| The new bundle's signatures do not verify | The message fails; the stored key and session are kept |
| The connection is lost, or iOS stops the app, before the receipt | The message fails (on the next launch if the app was stopped); the server may still deliver it |
| The frame is invalid | Receipt "rejected"; the message fails |
| A frame that cannot be read at all | As today: the connection closes, so its message fails |

## Privacy & security gate

| Data | Where | Justification |
|------|-------|---------------|
| `toIdentityKey` | Message frame | Lets the server spot keys it has replaced. It is a public key the server already gives out |
| `recipient_identity_key` | `encrypted_message` | Lets the backlog leave out messages nobody can open. The server already knew the key when it stored the message |
| Receipt (`messageId`, outcome) | Frame to the sender only | Tells the sender whether the message was stored |
| Seen keys and notices | The app's encrypted database | Shows each change once; never logged |

**Threat model:** someone who takes over a contact's account, or a dishonest server, can still offer new keys. The notice
is then the only warning, which the user accepted; verifying keys would close this. Until a contact has a reply, their
messages carry their identity key unauthenticated, so a dishonest server can swap it and cause false notices, repeatedly.
It cannot read messages that way.

## Testing
- **Automated (server):** every server scenario against real Postgres and Kafka, including a registration racing a send, and a
  receipt and a delivery written to one session at the same time.
- **Automated (app):** real libsignal stores for two people, where one registers again, in both directions; receipts,
  timeout, order, leaving the chat and one-fetch cases with a fake transport; the notice survives a relaunch; fixtures decode.
- **Manual acceptance** (two simulators, real server): chat; send and go straight back; delete and reinstall Cloak on one; send from each side;
  check the notice, that nothing is lost afterwards, and the line on the reinstalled phone.

## Open risks & deferred

| Item | Owner feature |
|------|-------------|
| Messages sent while the contact is signed out are encrypted for keys that no longer exist, and are lost; the notice says so | Approach 3, if ever needed |
| Verifying a contact's keys | Not planned; add to "Later" |
| A failed message cannot be sent again from the app | Feature 4 |

## Builder's discretion
- Names and shapes of types, tables and the receipt tracker; how the view model is split.
- The notice's look, following `app/docs/DESIGN_SYSTEM.md` and the day separator.

## Amendments

| Date | Version | Change |
|------|---------|--------|
| 2026-12-25 | 1.1 | Found while building. When the stored key and the session differ on this phone, the app recovers as it does after the server's refusal, with the same limit of one key fetch and one try per message; otherwise sending would stay blocked until the contact writes again. It gives a dishonest server nothing new, because it can already refuse any message. The false-notice limit is added to the threat model. The user was told while the build ran and had not answered when this was written; approved on 2026-12-26 (1.3). |
| 2026-12-25 | 1.2 | Error table: a late message made with old keys, opened during a resend, can fail the message being sent. Found in review and kept: using the same bundle twice to close the gap could reuse a one-time prekey and make an accepted message impossible to open. No scenario changes. |
| 2026-12-26 | 1.3 | The user approved amendment 1.1: the app also accepts a contact's new keys when it finds the mismatch itself. The envelope contract is 1.3, wording only. No behaviour or scenario changes. |
| 2026-12-26 | 1.4 | From the final review: Kafka can block for 5 s, not 10. Known limit, kept: the key is checked when a message is stored, so one still in Kafka when the recipient reinstalls reaches the new install; with that chat open, it shows that a message couldn't be opened. It could not have been read either way. No scenario changes. |
