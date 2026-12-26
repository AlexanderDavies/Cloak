# message-history Specification

- **Last changed by:** changes/archive/2026-12-26-sign-out

## Purpose
A user's history: the server's stateless backlog of ciphertext addressed to a device, and the app's local encrypted history, which is authoritative once a message is decrypted (decrypt once).

## Requirements
### Requirement: Backlog
`GET /v1/messages` SHALL return the ciphertext addressed to the caller in `(created_at, id)` order, keyset-paginated with an opaque cursor, withholding rows that have not settled. It SHALL leave out messages made for identity keys the caller's device has since replaced, and SHALL say whether there were any.

#### Scenario: Backlog pages in order
- **WHEN** a device pages through its backlog
- **THEN** messages arrive in order across pages via the cursor

#### Scenario: Unsettled rows are withheld
- **WHEN** a row is newer than the settle window
- **THEN** it is not returned yet

#### Scenario: Tied rows are returned once
- **WHEN** two rows share a timestamp across a page boundary
- **THEN** each is returned exactly once

#### Scenario: Only the caller's messages are returned
- **WHEN** a user fetches the backlog
- **THEN** only messages addressed to them are returned

#### Scenario: Malformed cursor is rejected
- **WHEN** the cursor is malformed
- **THEN** the response is 400

#### Scenario: Page size is capped
- **WHEN** a limit over 200 is asked for
- **THEN** at most 200 messages are returned

#### Scenario: Messages for replaced keys are left out
- **GIVEN** a user has registered new keys
- **WHEN** they fetch their backlog
- **THEN** messages for the earlier keys are left out and the response says there were some

#### Scenario: No earlier messages are reported without a key change
- **WHEN** a user whose keys have not changed fetches their backlog
- **THEN** the response says there were none for earlier keys

### Requirement: Backlog sync
The app SHALL decrypt each backlog message once, persist it, and advance its cursor; it SHALL skip and count a message that cannot be decrypted, and stop without advancing when persisting fails. After the first completed sync on a new install, or after a sign-out, it SHALL say, once, when messages for earlier keys were left out.

#### Scenario: Backlog is decrypted, persisted and the cursor advanced
- **WHEN** the backlog has new messages
- **THEN** each is decrypted, persisted and the cursor advances

#### Scenario: Stored message is not decrypted again
- **WHEN** a backlog message is already stored
- **THEN** it is skipped without decrypting and the cursor advances

#### Scenario: Undecryptable message is skipped
- **WHEN** a backlog message cannot be decrypted
- **THEN** it is skipped, counted and sync continues

#### Scenario: Persist failure stops sync
- **WHEN** persisting a decrypted message fails
- **THEN** sync stops and the cursor does not advance

#### Scenario: User is told how many were skipped
- **WHEN** sync skipped undecryptable messages
- **THEN** the conversation list tells the user how many

#### Scenario: Earlier messages are explained once
- **WHEN** the first completed sync on a new install, or after a sign-out, reports messages for earlier keys
- **THEN** the conversation list says messages from before the sign-in on this iPhone can't be shown
- **AND** later launches do not say it again

### Requirement: Local history
The app SHALL restore threads from its encrypted store without the network, ordered by the sender's `sentAt` from inside the payload, and SHALL record each send as sending, sent or failed. A message SHALL be sent only once the server's receipt says it was accepted.

#### Scenario: Thread is restored from the store
- **WHEN** a thread opens
- **THEN** its stored messages are shown

#### Scenario: Thread is ordered by send time
- **WHEN** messages are loaded
- **THEN** they are in `sentAt` order

#### Scenario: Late arrival slots into place
- **WHEN** a message arrives with an earlier `sentAt` than the last shown
- **THEN** it is inserted in order, not appended

#### Scenario: Failed send is marked failed
- **WHEN** the transport fails a send
- **THEN** the message is marked failed on screen and in the store

#### Scenario: Interrupted sends are failed on relaunch
- **WHEN** the app relaunches with messages still sending
- **THEN** only those are marked failed

#### Scenario: Accepted message is marked sent
- **WHEN** the server's receipt says a message was accepted
- **THEN** it is marked sent on screen and in the store

#### Scenario: Rejected message is marked failed
- **WHEN** the receipt says a message was rejected
- **THEN** it is marked failed on screen and in the store

#### Scenario: Missing receipt fails the message
- **WHEN** no receipt arrives within 10 seconds, or the connection is lost first
- **THEN** the message is marked failed

#### Scenario: Leaving the chat does not fail a message
- **WHEN** the user leaves the chat or the app before the receipt arrives
- **THEN** the app keeps waiting for the receipt, and the message is marked sent or failed by it

#### Scenario: Late refusal leaves the message failed
- **WHEN** a receipt saying the recipient's keys changed arrives for a message already marked failed
- **THEN** it stays failed and is not sent again

#### Scenario: Late acceptance corrects a failed message
- **WHEN** an accepted receipt arrives for a message already marked failed
- **THEN** it is marked sent

### Requirement: Conversation list
The app SHALL list conversations newest first with each one's latest message, and SHALL surface a failure to read them instead of showing an empty list.

#### Scenario: Conversations are newest first
- **WHEN** the list loads
- **THEN** conversations are ordered by their latest message, newest first

#### Scenario: Read failure is surfaced
- **WHEN** reading the store fails
- **THEN** the list shows an error instead of emptying
