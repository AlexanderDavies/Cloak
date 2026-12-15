# messaging Specification

- **Last changed by:** changes/archive/2026-06-10-walking-skeleton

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
