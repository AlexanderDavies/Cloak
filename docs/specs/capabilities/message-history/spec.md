# message-history Specification

- **Last changed by:** changes/archive/2026-07-29-slice-3-double-ratchet-history

## Purpose
A user's history: the server's stateless backlog of ciphertext addressed to a device, and the app's local encrypted history, which is authoritative once a message is decrypted (decrypt once).

## Requirements
### Requirement: Backlog
`GET /v1/messages` SHALL return the ciphertext addressed to the caller in `(created_at, id)` order, keyset-paginated with an opaque cursor, withholding rows that have not settled.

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

### Requirement: Backlog sync
The app SHALL decrypt each backlog message once, persist it, and advance its cursor; it SHALL skip and count a message that cannot be decrypted, and stop without advancing when persisting fails.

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

### Requirement: Local history
The app SHALL restore threads from its encrypted store without the network, ordered by the sender's `sentAt` from inside the payload, and SHALL record each send as sending, sent or failed.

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

### Requirement: Conversation list
The app SHALL list conversations newest first with each one's latest message, and SHALL surface a failure to read them instead of showing an empty list.

#### Scenario: Conversations are newest first
- **WHEN** the list loads
- **THEN** conversations are ordered by their latest message, newest first

#### Scenario: Read failure is surfaced
- **WHEN** reading the store fails
- **THEN** the list shows an error instead of emptying
