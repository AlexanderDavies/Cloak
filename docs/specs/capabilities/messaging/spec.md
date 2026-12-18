# messaging Specification

- **Last changed by:** changes/archive/2026-07-29-slice-3-double-ratchet-history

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
The app SHALL send and receive envelopes as JSON text frames and SHALL ignore text that is not an envelope.

#### Scenario: Envelope round-trips through a frame
- **WHEN** the app encodes an envelope and decodes the text
- **THEN** it gets the same envelope

#### Scenario: Non-envelope text is ignored
- **WHEN** the app receives text that is not an envelope
- **THEN** it decodes to nothing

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
