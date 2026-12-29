# message-history Specification

- **Last changed by:** changes/archive/2026-12-29-offline-delivery-app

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
The app SHALL fetch the backlog after every connect, and once more after the server's settle window. It SHALL decrypt and persist each received message in one step that either completes or changes nothing, and then advance the cursor of a backlog message. It SHALL skip and count a message that cannot be decrypted. When reading or writing the store fails, it SHALL stop without advancing. It SHALL repeat a failed fetch or a stopped sync by itself. After the first completed sync on a new install, or after a sign-out, it SHALL say, once, when messages for earlier keys were left out.

#### Scenario: Reconnecting fetches missed messages
- **WHEN** the app connects again after messages were sent to the user
- **THEN** they are fetched and shown without the user doing anything

#### Scenario: Failed fetch is repeated
- **WHEN** fetching the backlog fails
- **THEN** it is tried again by itself, and "Connecting…" shows if that takes longer than 3 seconds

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
- **THEN** sync stops, the cursor does not advance and the conversation list says that saving failed

#### Scenario: Failed save loses nothing
- **GIVEN** a message, live or from the backlog, could not be saved
- **WHEN** the store works again
- **THEN** the app fetches the message again by itself, opens it and shows it

#### Scenario: Store failure is not an unopened message
- **WHEN** a message cannot be decrypted because the store cannot be read
- **THEN** it is not counted as one that cannot be opened

#### Scenario: User is told how many were skipped
- **WHEN** messages that cannot be opened were skipped, live or in a sync
- **THEN** the conversation list tells the user how many, counting each once and leaving out those already told in a chat

#### Scenario: Earlier messages are explained once
- **WHEN** the first completed sync on a new install, or after a sign-out, reports messages for earlier keys
- **THEN** the conversation list says messages from before the sign-in on this iPhone can't be shown
- **AND** later launches do not say it again

### Requirement: Local history
The app SHALL restore threads from its encrypted store without the network, ordered by the sender's `sentAt` from inside the payload, and SHALL show each outgoing message as waiting to send, sending, sent or not sent. A message SHALL be sent only once the server's receipt says it was accepted.

#### Scenario: Thread is restored from the store
- **WHEN** a thread opens
- **THEN** its stored messages are shown

#### Scenario: Thread is ordered by send time
- **WHEN** messages are loaded
- **THEN** they are in `sentAt` order

#### Scenario: Late arrival slots into place
- **WHEN** a message arrives with an earlier `sentAt` than the last shown
- **THEN** it is inserted in order, not appended

#### Scenario: Accepted message is marked sent
- **WHEN** the server's receipt says a message was accepted
- **THEN** it is marked sent on screen and in the store

#### Scenario: Rejected message is marked not sent
- **WHEN** the receipt says a message was rejected
- **THEN** it is marked not sent on screen and in the store

#### Scenario: Leaving the chat does not stop a message
- **WHEN** the user leaves the chat before the receipt arrives
- **THEN** the app goes on sending it, and the chat shows its result when it is opened again

#### Scenario: Late refusal leaves the message not sent
- **WHEN** a receipt saying the recipient's keys changed arrives for a message already marked not sent
- **THEN** it stays not sent and is not sent again by itself

#### Scenario: Late acceptance corrects an unsent message
- **WHEN** an accepted receipt arrives for a message already marked not sent, or being tried again
- **THEN** it is marked sent and not tried again

### Requirement: Conversation list
The app SHALL list conversations newest first with each one's latest message, SHALL mark a conversation whose latest message was not sent, and SHALL surface a failure to read them instead of showing an empty list.

#### Scenario: Conversations are newest first
- **WHEN** the list loads
- **THEN** conversations are ordered by their latest message, newest first

#### Scenario: Unsent latest message is marked
- **WHEN** the latest message of a conversation is not sent
- **THEN** its row says "Not sent" with a symbol and the message

#### Scenario: Read failure is surfaced
- **WHEN** reading the store fails
- **THEN** the list shows an error instead of emptying

### Requirement: Saved messages are deleted
`POST /v1/messages/saved` SHALL delete the server's copies of the listed messages that are addressed to the caller and to the device named in the request, and of no others. It SHALL succeed whether or not there were any, and SHALL reject a malformed request or more than 200 ids without deleting anything.

#### Scenario: Confirmed message is deleted
- **WHEN** a device confirms that it saved a message
- **THEN** the server no longer stores it and the backlog no longer returns it

#### Scenario: Another user's message is kept
- **WHEN** a user confirms a message addressed to someone else
- **THEN** the message is kept and the response is the same as for a deleted one

#### Scenario: Another device's copy is kept
- **WHEN** a device confirms a message addressed to another device of the same user
- **THEN** the message is kept

#### Scenario: Repeated confirmation succeeds
- **WHEN** a device confirms the same message twice
- **THEN** both requests succeed

#### Scenario: Malformed confirmation is rejected
- **WHEN** a confirmation has an id that is not a UUID, or more than 200 ids
- **THEN** the response is 400 and nothing is deleted

#### Scenario: Unauthenticated confirmation is rejected
- **WHEN** a confirmation is sent without a token
- **THEN** the response is 401

### Requirement: Undelivered messages expire
The server SHALL delete a message 30 days after storing it. When the message could still have been opened by its device, the device's backlog response SHALL from then on give the time of the latest such deletion, until the device registers a new identity key.

#### Scenario: Old message is deleted
- **WHEN** a message has been stored for more than 30 days
- **THEN** the server deletes it

#### Scenario: Newer message is kept
- **WHEN** a message has been stored for less than 30 days and is not confirmed
- **THEN** the backlog still returns it

#### Scenario: Backlog tells of expired messages
- **WHEN** a user fetches their backlog after a message for them expired
- **THEN** the response gives the time of the latest expiry

#### Scenario: No expiry is reported without one
- **WHEN** a user none of whose messages expired fetches their backlog
- **THEN** the response gives no expiry time

#### Scenario: Expired message for earlier keys is not reported
- **WHEN** a message made for an identity key the device has since replaced expires
- **THEN** the backlog gives no expiry time for it

#### Scenario: New keys clear the expiry time
- **GIVEN** a device whose backlog gives an expiry time
- **WHEN** it registers a new identity key
- **THEN** its backlog gives no expiry time

### Requirement: Live updates
The app SHALL save every message that arrives on its connection, whichever screen is open, and show it at once in the conversation list and in its open chat.

#### Scenario: List updates live
- **WHEN** a message arrives while the conversation list is open
- **THEN** its conversation moves to the top with the new message

#### Scenario: Message for another chat is saved
- **WHEN** a message from one contact arrives while another contact's chat is open
- **THEN** it is saved and is there when its own chat is opened

### Requirement: Repeated deliveries
The app SHALL check whether a message is already stored before decrypting it, whichever way it arrives, and SHALL skip one that is.

#### Scenario: Second copy is skipped
- **WHEN** a stored message arrives again, live or in the backlog
- **THEN** it is not decrypted, shows once and causes no error

#### Scenario: Same message both ways at once
- **WHEN** one message arrives live while the backlog that contains it is being read
- **THEN** it is decrypted once and shows once

### Requirement: Confirming saved messages
The app SHALL confirm to the server each received message once it is saved, and each message it can never open once the user has been told. It SHALL keep a confirmation until the server has answered it, also across relaunches, and SHALL NOT confirm a message that it failed to save. When the device gets a new identity key, it SHALL drop every confirmation not yet answered.

#### Scenario: Saved message is confirmed
- **WHEN** a message is saved, live or from the backlog
- **THEN** the app confirms its id

#### Scenario: Repeated copy is confirmed
- **WHEN** a copy of a stored message arrives
- **THEN** its id is confirmed again

#### Scenario: Unopened message is confirmed after telling
- **WHEN** a message cannot be opened
- **THEN** its id is confirmed only after the user has been shown that a message couldn't be opened

#### Scenario: Locked screen does not count as told
- **WHEN** a message cannot be opened while the app is locked
- **THEN** its id is not confirmed until the user has unlocked the app and seen the count

#### Scenario: Unsaved message is not confirmed
- **WHEN** a received message cannot be saved
- **THEN** its id is not confirmed

#### Scenario: Failed confirmation is repeated
- **WHEN** a confirmation gets no answer, or the app is closed first
- **THEN** it is sent again later

#### Scenario: New keys drop confirmations
- **GIVEN** confirmations that have not been answered
- **WHEN** the device gets a new identity key
- **THEN** they are never sent again

#### Scenario: Earlier history is confirmed once
- **WHEN** the app is updated with received messages already stored
- **THEN** all of them are confirmed once

### Requirement: Expired messages notice
The conversation list SHALL say, once for each expiry time the server gives, that some messages sent to the user were not delivered within 30 days and were deleted. An app updated with received messages already stored SHALL first confirm them, and SHALL treat the time given by the next fetch as already told.

#### Scenario: Expiry is told once
- **WHEN** a fetch gives an expiry time the user has not been told about
- **THEN** the conversation list shows the notice
- **AND** it does not show again for that time after a relaunch

#### Scenario: Later expiry is told again
- **WHEN** a fetch gives a later expiry time than the one told
- **THEN** the notice shows again

#### Scenario: Stored history causes no false notice
- **GIVEN** an updated app whose stored messages expired on the server
- **WHEN** it has confirmed its history and fetches again
- **THEN** no notice shows for that expiry time

#### Scenario: Time without fractional seconds is read
- **WHEN** the expiry time has no fractional seconds, or has 3 or 6 digits of them
- **THEN** the app reads it
