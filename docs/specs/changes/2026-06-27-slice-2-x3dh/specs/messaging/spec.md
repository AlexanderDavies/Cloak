## ADDED Requirements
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
