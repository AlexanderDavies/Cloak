# Reliable delivery (server) — Design

- **Status:** Approved 2026-12-27
- **Version:** 1.3
- **Date:** 2026-12-26
- **Branch:** `feature/2026-12-26-reliable-delivery`
- **Roadmap feature:** 4 (Offline delivery), part 1 of 2, with H1 and H3
- **Builds on:** `changes/archive/2026-07-29-slice-3-double-ratchet-history`, `changes/archive/2026-12-24-contact-key-change`
- **Capabilities:** modified `messaging`, `message-history`, `device-keys`, `observability`
- **Contracts:** `docs/contracts/feature4-saved-messages.md` (1.2, new), `docs/contracts/slice3-message-envelope.md` (1.5,
  compatible), `docs/contracts/slice3-message-history.md` (1.4, compatible),
  `docs/contracts/slice1-device-key-bundle.md` (1.1, compatible)

## Why
A message sent while either person is offline should arrive, in order, and show up once. The app will soon send a
message again by itself (part 2), but today a repeated message overwrites the stored one, a Kafka failure or a crash
loses the live delivery, and the server keeps every message forever. The server has to be made safe first.

## What changes
- A message sent again with the same id is stored and delivered as one message — see
  [`specs/messaging/spec.md`](specs/messaging/spec.md)
- Live delivery survives a Kafka outage or a server crash, and a delivery that keeps failing is set aside, not lost
- Long messages no longer close the connection
- The recipient's device says which messages it has saved, and the server deletes its copies — see
  [`specs/message-history/spec.md`](specs/message-history/spec.md)
- An undelivered message is deleted after 30 days, and the backlog says that this has happened
- Two registrations of one device at the same moment cannot mix — see
  [`specs/device-keys/spec.md`](specs/device-keys/spec.md)
- Stuck and failed deliveries are counted — see [`specs/observability/spec.md`](specs/observability/spec.md)

## Goals / Non-goals / Anti-goals
- **Goals:** sending the same message again is always safe; a stored message is never lost before its device has saved it
  or 30 days have passed; the server holds as little about who wrote to whom as it can.
- **Non-goals:** everything in the app (part 2: waiting and resending, one connection that comes back by itself, the
  live conversation list, confirming saved messages, the notices); more than one device per person (Feature 5); telling the
  sender that a message was delivered or expired (Feature 8); running several server instances; topics and
  schemas as code (R4); alerts (R3).
- **Anti-goals:** a message deleted that its device has not saved; one device's confirmation deleting another device's
  copy; a `sub`, key or ciphertext in a log or metric; live messages that feel slower than today.

## Approaches

| Approach | Trade-off |
|---|---|
| **1. Live over the WebSocket, catch up over REST, then confirm (picked by the user)** | Extends tested code, and the long-poll fallback and push need the fetch anyway. A message can arrive both ways, so the app skips the second copy |
| 2. The server sends all waiting messages over the WebSocket on connecting | One route, but replaces the working fetch, and the long-poll fallback needs a second route anyway |
| 3. The WebSocket only says that something is waiting | One route, but an extra round trip for every message, and the fetch withholds messages for a few seconds |

The user also agreed to split the feature: the server first, then the app.

## Locked decisions

| Decision | Choice | Alternatives considered | Why |
|----------|--------|-------------------------|-----|
| When a message is deleted (picked by the user) | When its device says it is saved, or after 30 days | Everything after 30 days; keep forever | The key that opens it is used up, so the copy helps nobody and only records who wrote to whom |
| Whose copy (agreed with the user) | Only the copy addressed to the confirming device | By message | Feature 5 makes one copy per device; one device must not delete another's |
| How a device confirms | `POST /v1/messages/saved` with up to 200 ids | A WebSocket frame | Works for live, fetched, long-poll and push-woken messages alike |
| Unknown ids in a confirmation | Ignored, still 204 | 404 | Makes repeating it safe, and tells a caller nothing about other people's messages |
| A repeated id, same sender and recipient device | Keep the first copy, answer "accepted", publish nothing new | Overwrite, as today | The first copy may already be delivered |
| The same, but the stored copy was made for keys since replaced | Replace it, as a new message | Keep it | Nobody can open the stored copy |
| A repeated id from another sender, or to another recipient or device | "rejected" | Overwrite | Nobody can replace or probe another person's message |
| A repeat after the copy was confirmed and deleted | Stored and delivered again; the app skips it by id and confirms it | Remember deleted ids | Remembering ids would keep the record that deleting removes |
| Live delivery after a crash | An outbox row, stored in the same transaction as the message | Send to Kafka after the commit, as today | Neither can then exist without the other |
| What the outbox row holds | A reference to the message, removed with it, and the trace context | A copy of the envelope | No second copy of the ciphertext to delete |
| When the outbox is sent | At once after the commit, on another thread; a poll every second picks up the rest | Polling only | Polling alone would slow every live message |
| What the Kafka record holds | Only the message id, the recipient's `sub` and device number; the consumer reads the message from the database | The whole envelope with its ciphertext, as today | No second copy of the ciphertext survives the deletion, and a record left from a replaced copy can never deliver something the device cannot open |
| Order | The backlog is in order and the app shows messages by the time they were sent. Live delivery keeps the order normally, but not across a failed publish | Strict live order, one message at a time per recipient | One stuck message would hold up all later ones; the app places a late message correctly anyway |
| Several pollers | Rows are claimed for a limited time with `FOR UPDATE SKIP LOCKED`; nothing is held while Kafka answers | ShedLock | Same safety with no new dependency, and the database ends transactions idle for 10 s |
| A record delivered twice | The consumer skips a message that is no longer stored, or was made for keys since replaced; otherwise it is sent again and the app skips it by id | A table of processed ids | Same reason as above: no lasting record |
| Failed deliveries | A faulty record: 3 tries with backoff, then `cloak.messages.dlq`. The database or Schema Registry being down: wait and keep trying | Log and skip, as today; 3 tries for everything | Never silently dropped, and an outage does not empty the topic into the dead letters. The topic is renamed with R4 |
| Kafka retention | Outbound 1 hour, dead letters 7 days | Kafka's default of 7 days | Records still say who received a message and when. The database is what a late recipient reads from |
| Telling the recipient about expired messages | The backlog response carries the time of the last expiry; the app remembers what it has told | A flag to reset | The server keeps one time per device and no list |
| Largest WebSocket frame | 64 KB | Tomcat's default, 8 KB | At 8 KB a text of a few thousand characters closes the connection, and sending it again would do so each time |

## Component map
- **server** — `RouteMessageUseCase` stores message and outbox row; an outbox publisher; the consumer with retries and
  dead letters; the confirmation endpoint; an hourly expiry job; device registration with a version check.
- **db** — outbox table, an index on `encrypted_message.created_at`, `device.version` and `device.messages_expired_at`,
  `uuidv7()` device ids.
- **queue** — retention for the outbound and dead-letter topics, in `create-topics.sh` and `KafkaTopicsConfig`.
- **app** — unchanged; it ignores the new response field. **iam, obs** — unchanged.

## End-to-end flow
1. Alice's app sends a message. The server stores it with an outbox row and answers "accepted".
2. The publisher sends the row to Kafka, waits for the broker's answer and deletes the row. If Kafka is down, the row stays
   and is tried again.
3. The consumer delivers the message to Bob's open connections. If he has none, the message waits in the database.
4. If Alice's app got no answer, it sends the message again with the same id. The server keeps the first copy and
   answers "accepted".
5. Bob's app saves the message, live or from the backlog, and confirms it. The server deletes the copy.
6. If Bob never comes, the hourly job deletes the message after 30 days and notes the time on his device. His next
   backlog response carries that time.

## Component detail
- **Reading frames:** Kafka is no longer called on the thread that reads a connection's frames.
- **Kafka record:** the Avro schema loses the fields it no longer needs, which stays `BACKWARD` compatible, so records
  published before the upgrade can still be read. Short retention also needs a short `segment.ms`, and topics that already
  exist have to be altered.
- **A replaced copy** counts as a new message: it gets a new `created_at`, so it is not behind the recipient's cursor. A repeat
  that itself names an outdated key is refused with `recipientKeysChanged`, as today.
- **Expiry:** by the database clock, in bounded batches. The time is noted only when an expired message could still have been
  opened: not for one made for keys since replaced, which the device could never have read. Registering a new identity key
  clears the time.
- **Confirming** is allowed for a message that can never be opened, once the app has told the user. The contract says so.
- **Two registrations at once:** `@Version` on the device row. The later one gets 409 `CONFLICT` and may be repeated; so
  does the loser of two first registrations. Registering the same identity key again must raise the version too.
- **`messagesExpiredAt`** is about the caller's only device. Feature 5 has to say which device is asking. A message stored
  without a key counts as one the device could have opened.
- **Until part 2 ships,** today's app shows "A message couldn't be opened" for a second live copy, because it decrypts before
  checking the id. Nothing is lost, it takes a crash or a Kafka outage, and there are no released apps, so it is accepted.
- **Existing rows:** the first expiry run deletes messages older than 30 days. Until part 2 ships no app confirms, so
  messages it already has can expire and be reported as expired. Part 2 must confirm its stored history once, before it
  first shows the notice. There are no released apps yet.

## Error handling & resilience

| Failure | Behaviour |
|---------|-----------|
| Kafka is down | Messages are stored and accepted; live delivery catches up when it returns |
| The server stops between storing and publishing | The outbox row is sent after the restart |
| The server stops between publishing and deleting the row | The record is sent twice; the app skips the second copy |
| The database is down | Sending: as today, no receipt, and the connection closes. Live delivery waits and goes on when it is back |
| The Schema Registry is down | Publishing and live delivery wait and go on when it is back |
| A record cannot be decoded | Straight to the dead-letter topic; the next record is handled |
| The confirmation is lost | The app repeats it; the message stays until then |
| The expiry job stops part-way | The next run goes on from there |

## Privacy & security gate

| Data | Where | Justification |
|------|-------|---------------|
| Confirmed message ids and device number | Request to the server | Lets it delete the copies. It shows when a device saved a message; the server already sees when it delivers or serves one. Not stored or logged per user |
| `device.messages_expired_at`, returned as `messagesExpiredAt` | Database, and the response to its owner | Lets the app say that messages were lost. One time per device, no sender and no count |
| Outbox row | Database | A message id and trace context, gone once published |

Net effect: the server keeps less. Kafka no longer holds ciphertext; its records, which name a message and its recipient,
go after about an hour, or 7 days for a failed delivery. Copies can remain in any database backups made by whoever runs
the server.

## Testing
- **Automated:** every scenario against real Postgres and Kafka: two sends of one id at the same moment, a Kafka outage
  and recovery, a database outage while consuming, a server stopped between storing and publishing, a redelivered record, undecodable bytes, and
  confirmations from another user and another device. Time is moved by back-dating rows. Fixtures for the new contract.
- **Manual acceptance** (two simulators, today's app): chat both ways; stop Kafka, send, start it again and see the message
  arrive in the open chat (leave the conversation list alone meanwhile, as a sync could fetch it first); send a text of 5,000 characters.

## Open risks & deferred

| Item | Owner feature |
|------|-------------|
| Waiting, resending, confirming, reconnecting and the expiry notice | Feature 4, part 2 |
| A text too long for one 64 KB frame still closes the connection; the app must limit its length | Feature 4, part 2 |
| Alice still sees "Sent" on a message that expired | Feature 8 |
| Alerts on stuck and dead-lettered deliveries, with runbooks | R3 |
| Live delivery works only on the instance holding the connection | Before running more than one instance |

## Builder's discretion
- Names and shapes of types, tables and metrics; batch sizes, claim time and backoff.
- How the publisher is woken after the commit.
- How migrations are split.

## Amendments

| Date | Version | Change |
|------|---------|--------|
| 2026-12-27 | 1.1 | Found while planning: the new endpoint's 400 code is `INVALID_REQUEST`, which the server already uses for bad input. No scenario changes. |
| 2026-12-27 | 1.2 | Task 1's review: the text now says, as the scenario already did, that only a repeat naming the current key replaces a stored copy. The envelope contract says the same (still 1.4, not released). |
| 2026-12-27 | 1.3 | Final review: the contract versions above. The saved-messages contract now says that a client drops confirmations it has not sent when its device's keys change; the other two are clearer, with nothing new in them. No scenario changes. |
