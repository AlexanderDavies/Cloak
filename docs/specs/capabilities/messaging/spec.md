# messaging Specification

- **Last changed by:** small-change/key-notice-names-sign-out

## Purpose
Moving a message from one user's device to another's: the app's WebSocket frames, the server's authenticated ingest, persistence of opaque ciphertext, the Kafka hop keyed by recipient, and live delivery to the recipient's open sessions. The server never reads content.

## Requirements
### Requirement: Authenticated WebSocket ingest
The server SHALL accept message frames on `/ws` only from a client that authenticated at the handshake, and SHALL take the sender from the token, never from the frame.

#### Scenario: Authenticated client's message is persisted
- **WHEN** an authenticated client sends a valid envelope over `/ws`
- **THEN** the server persists it

#### Scenario: Unauthenticated client is rejected
- **WHEN** a client opens `/ws` without a valid token
- **THEN** the handshake is rejected

### Requirement: Opaque ciphertext
The server SHALL store and forward ciphertext byte for byte and SHALL never render it as text.

#### Scenario: Stored ciphertext reloads unchanged
- **WHEN** a message is persisted and read back
- **THEN** its ciphertext bytes are identical

#### Scenario: Ciphertext never prints its bytes
- **WHEN** a message's ciphertext is converted to a string
- **THEN** no ciphertext bytes appear

### Requirement: Persist then publish
The server SHALL persist a routed message and then publish it to `cloak.messages.outbound` as an Avro envelope keyed by the recipient's `sub`.

#### Scenario: Published record is keyed by recipient
- **WHEN** a message is routed
- **THEN** an Avro envelope keyed by the recipient's `sub` is published to `cloak.messages.outbound`

### Requirement: Live delivery
The server SHALL deliver each published message to every open session of its recipient, stamped with the sender's `sub`, and one failing session SHALL NOT stop delivery to the others.

#### Scenario: Recipient's open session receives the message
- **WHEN** Alice sends Bob a message while Bob is connected
- **THEN** Bob's session receives it with Alice's `sub` stamped by the server

#### Scenario: Closed session is skipped
- **WHEN** one of the recipient's sessions has closed
- **THEN** delivery skips it

#### Scenario: Failing session does not block others
- **WHEN** sending to one session fails
- **THEN** the recipient's other sessions still receive the message

### Requirement: App message frames
The app SHALL send and receive envelopes as JSON text frames and SHALL ignore text that is neither an envelope nor a receipt.

#### Scenario: Envelope round-trips through a frame
- **WHEN** the app encodes an envelope and decodes the text
- **THEN** it gets the same envelope

#### Scenario: Non-envelope text is ignored
- **WHEN** the app receives text that is neither an envelope nor a receipt
- **THEN** it decodes to nothing

#### Scenario: Envelope names the recipient's key
- **WHEN** the app builds an outbound envelope
- **THEN** it carries the public identity key its ciphertext was made for

### Requirement: Session establishment
The app SHALL establish a Signal session from a fetched bundle (PQXDH) only after verifying the signed and Kyber prekey signatures, with or without a one-time prekey.

#### Scenario: Session from a bundle with a one-time prekey
- **WHEN** the bundle has a one-time prekey
- **THEN** a session is established

#### Scenario: Session from a bundle without a one-time prekey
- **WHEN** the bundle has no one-time prekey
- **THEN** a session is still established

#### Scenario: Tampered signed prekey is rejected
- **WHEN** the signed prekey's signature does not verify
- **THEN** no session is established

#### Scenario: Tampered Kyber prekey is rejected
- **WHEN** the Kyber prekey's signature does not verify
- **THEN** no session is established

### Requirement: End-to-end encryption
The app SHALL encrypt each message for the recipient's device and decrypt both prekey and normal messages; only ciphertext SHALL leave the device.

#### Scenario: Prekey then normal message round-trip
- **WHEN** Alice sends a first (prekey) message and Bob replies (normal)
- **THEN** each side decrypts the other's plaintext

#### Scenario: Envelope carries ciphertext not plaintext
- **WHEN** the app builds an outbound envelope
- **THEN** its ciphertext does not contain the plaintext

#### Scenario: Decrypt failure surfaces an error
- **WHEN** an inbound message cannot be decrypted
- **THEN** the thread shows an error and does not crash

### Requirement: One bundle fetch per session
The app SHALL fetch a recipient's bundle only when it has no session with them, once even under concurrent sends.

#### Scenario: Concurrent first sends fetch once
- **WHEN** two first messages are sent at once
- **THEN** the bundle is fetched once

#### Scenario: Existing session is reused
- **WHEN** a session already exists
- **THEN** sending fetches no bundle

### Requirement: Conversation identity
A 1:1 conversation's id SHALL be the SHA-256 hex of its two members' sorted `sub`s, computed the same way by the server and the app.

#### Scenario: Server derives an order-independent id
- **WHEN** the server derives the id for two `sub`s in either order
- **THEN** it is the SHA-256 of the sorted pair

#### Scenario: App derives the same id
- **WHEN** the app derives the id for the same pair
- **THEN** it matches the server's

### Requirement: Frame validation
The server SHALL drop a frame whose conversation id does not match its sender and recipient, whose message type is unsupported, or whose recipient `sub` is missing or longer than 255 characters, without persisting or delivering it.

#### Scenario: Mismatched conversation id is dropped
- **WHEN** a frame's conversation id does not match its two members
- **THEN** it is neither persisted nor delivered

#### Scenario: Unsupported message type is dropped
- **WHEN** a frame has an unsupported message type
- **THEN** it is neither persisted nor delivered

#### Scenario: Over-long recipient is dropped
- **WHEN** a frame's recipient `sub` is longer than 255 characters
- **THEN** it is neither persisted nor delivered

#### Scenario: Missing recipient is dropped
- **WHEN** a frame has no recipient `sub`
- **THEN** it is neither persisted nor delivered

### Requirement: Routing fields persisted
The server SHALL persist each message's routing fields (conversation id, sender and recipient device numbers, message type) with its ciphertext.

#### Scenario: Routing fields read back
- **WHEN** a message is persisted and read back
- **THEN** its routing fields are the ones sent

### Requirement: Message receipts
The server SHALL answer each readable message frame, on the connection that sent it, with a receipt naming the message and whether it was accepted, refused because the recipient's keys changed, or rejected as invalid. It SHALL send "accepted" only once the message is stored.

#### Scenario: Stored message is accepted
- **WHEN** a valid message is stored
- **THEN** its sender's connection receives an accepted receipt with its id

#### Scenario: Invalid frame is rejected
- **WHEN** a frame fails validation
- **THEN** its sender's connection receives a rejected receipt with its id

#### Scenario: Receipt goes only to the sender
- **WHEN** a message is accepted
- **THEN** the recipient's connections receive the message and no receipt

#### Scenario: Receipt and delivery at the same time
- **WHEN** a connection is due a receipt and a delivered message at the same time
- **THEN** it receives both

### Requirement: Outdated recipient keys
The server SHALL refuse a message that names an identity key other than the recipient's current one, without storing or delivering it, and SHALL accept a message that names no key.

#### Scenario: Message for replaced keys is refused
- **GIVEN** the recipient has registered new keys
- **WHEN** a message names their earlier identity key
- **THEN** it is neither stored nor delivered, and the receipt says the recipient's keys changed

#### Scenario: Message for current keys is accepted
- **WHEN** a message names the recipient's current identity key
- **THEN** it is stored and delivered

#### Scenario: Message naming no key is accepted
- **WHEN** a frame names no identity key
- **THEN** it is stored and delivered

#### Scenario: Registration racing a message
- **WHEN** the recipient registers new keys while a message for the old ones is being routed
- **THEN** it is either refused, or stored as a message for the old keys

### Requirement: Sending after a contact's keys change
When a message still waiting for its receipt is refused because the recipient's keys changed, the app SHALL fetch their new keys, start a new session and send the message again once, with the same id. It SHALL do the same, within the same limits, when the stored identity key is not the one the session uses. The user SHALL NOT need to do anything.

#### Scenario: Refused message is sent again
- **WHEN** a message is refused because the recipient's keys changed
- **THEN** it is sent again with the new keys and the same id, and the recipient can open it

#### Scenario: Refused after leaving the chat
- **WHEN** a message is refused after the user has left the chat
- **THEN** it is still sent again with the new keys

#### Scenario: Several refused messages keep their order
- **WHEN** several messages are refused together
- **THEN** the new keys are fetched once and the messages go out again in their original order

#### Scenario: Second refusal fails the message
- **WHEN** a message sent again is refused again
- **THEN** it is marked failed and not sent a third time

#### Scenario: Unavailable new keys fail the message
- **WHEN** the new keys cannot be fetched
- **THEN** the message is marked failed

#### Scenario: Forged new keys are not trusted
- **WHEN** the new bundle's signatures do not verify
- **THEN** the message is marked failed, and the contact's stored key and session are unchanged

#### Scenario: Stored key differs from the session
- **GIVEN** a contact whose stored identity key is not the one their session uses
- **WHEN** the user sends them a message
- **THEN** the new keys are fetched once, and the message is sent with them

### Requirement: Receiving after a contact's keys change
The app SHALL open a message that starts a new session with a contact's new identity key, and SHALL use the new session for its replies.

#### Scenario: Message from a reinstalled contact opens
- **GIVEN** a chat with a contact who has registered new keys
- **WHEN** their first message with the new keys arrives
- **THEN** it opens and shows in the same chat

#### Scenario: Reply uses the new session
- **WHEN** the user replies to that message
- **THEN** the contact can open the reply

### Requirement: Key change notice
The chat SHALL show a notice, kept in local history, when the contact's identity key is replaced by one not seen before for that contact. It SHALL say that the contact's security keys changed, what may have caused it, and that messages they had not received will not arrive.

#### Scenario: Notice names the likely causes
- **WHEN** the notice shows
- **THEN** it says that the contact may have a new iPhone, have reinstalled Cloak or have signed out and back in

#### Scenario: Change found when sending shows the notice
- **WHEN** a refused message leads to a new identity key
- **THEN** the chat shows the notice

#### Scenario: Change found when receiving shows the notice
- **WHEN** a message arrives with a new identity key, in an open chat or a backlog sync
- **THEN** the chat shows the notice

#### Scenario: Notice survives a relaunch
- **WHEN** the app relaunches after a key change
- **THEN** the notice is still in its place in the chat

#### Scenario: First keys show no notice
- **WHEN** a contact's identity key is stored for the first time
- **THEN** no notice shows

#### Scenario: One change shows one notice
- **WHEN** a late message made with the contact's earlier key arrives after the change
- **THEN** no further notice shows, then or when the new key is next used
