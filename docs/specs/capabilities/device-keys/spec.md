# device-keys Specification

- **Last changed by:** changes/archive/2026-12-26-reliable-delivery

## Purpose
A device's Signal key material: generated on the device, private parts kept only in the device's encrypted store, the public bundle published to the server's registry and fetched by others to start a session.

## Requirements
### Requirement: Publish a key bundle
The server SHALL store the calling device's public key bundle from `PUT /v1/keys`, replacing any earlier bundle of that device, and SHALL reject a malformed bundle. When two bundles for one device are published at the same moment, it SHALL store one of them whole and answer any it did not store with 409.

#### Scenario: Bundle is published
- **WHEN** an authenticated device publishes a valid bundle
- **THEN** the device and its prekeys are stored

#### Scenario: Republishing does not duplicate the device
- **WHEN** the same device publishes again
- **THEN** there is still one device row

#### Scenario: Malformed bundle is rejected
- **WHEN** a bundle has a wrong-length key
- **THEN** the response is 400 and nothing is stored

#### Scenario: Unauthenticated publish is rejected
- **WHEN** a bundle is published without a token
- **THEN** the response is 401

#### Scenario: Bundles published at the same moment do not mix
- **WHEN** two bundles for one device are published at the same moment
- **THEN** the stored identity key and prekeys all come from one bundle
- **AND** a bundle that was not stored is answered with 409 `CONFLICT`

### Requirement: Keys generated on the device
On first sign-in the app SHALL generate an identity key, a signed prekey and 100 one-time prekeys, persist them, publish the public bundle and mark the device registered; it SHALL NOT register again once registered. When it cannot read whether the device is registered, or cannot read its stored keys, it SHALL NOT generate or publish keys and SHALL surface the error. Once a complete identity is stored (its signed prekey and Kyber prekey present and signed by it), registration SHALL reuse it with those prekeys and SHALL NOT replace it; an incomplete or mismatched set was never published and is replaced; every publish SHALL carry newly generated one-time prekeys whose ids were never published before.

#### Scenario: First run generates and publishes keys
- **WHEN** a signed-in device has no keys
- **THEN** it generates, persists and publishes them and is marked registered

#### Scenario: Registered device does not register again
- **WHEN** a registered device relaunches
- **THEN** no keys are generated or published

#### Scenario: Failed publish keeps the keys for a retry
- **WHEN** publishing fails
- **THEN** the generated keys are kept, the device stays unregistered and the error surfaces

#### Scenario: Unreadable registration state stops registration
- **WHEN** the registration flag or the stored keys cannot be read
- **THEN** no keys are generated or published and the error surfaces

#### Scenario: Retry reuses the stored identity
- **WHEN** the device has stored keys but is not registered, because a publish failed or the registered flag was not saved
- **THEN** registration publishes the stored identity, signed prekey and Kyber prekey, and no new identity is generated

#### Scenario: Each publish carries new one-time prekeys
- **WHEN** the device publishes again
- **THEN** its one-time prekeys are newly generated, with ids never published before, and the earlier ones stay on the device

#### Scenario: Generator makes 100 one-time prekeys
- **WHEN** keys are generated
- **THEN** there is one identity key, one signed prekey and 100 one-time prekeys

### Requirement: Private keys never leave the device
The app SHALL upload only public key material and SHALL keep private keys in its encrypted store.

#### Scenario: Upload holds only public fields
- **WHEN** the app builds the bundle to upload
- **THEN** it contains only public fields

#### Scenario: Private key bytes are absent from the upload
- **WHEN** the upload JSON is inspected
- **THEN** no private key bytes appear in it

#### Scenario: Encrypted store round-trips
- **WHEN** the app writes to and reads from its SQLCipher database
- **THEN** the data round-trips

#### Scenario: Private keys survive a relaunch
- **WHEN** the key stores are rebuilt from the encrypted database
- **THEN** the private keys are restored

### Requirement: Fetch a prekey bundle
`GET /v1/keys/{sub}` SHALL return the user's public bundle and atomically consume one one-time prekey, never the same one twice, and SHALL return the bundle without one when none are left.

#### Scenario: Fetch consumes exactly one one-time prekey
- **WHEN** a bundle is fetched
- **THEN** it has every field and exactly one one-time prekey is marked consumed

#### Scenario: Concurrent fetches never share a prekey
- **WHEN** two bundles are fetched at once
- **THEN** they carry different one-time prekeys

#### Scenario: Exhausted device returns a bundle without one
- **WHEN** the device has no one-time prekey left
- **THEN** the bundle is returned without one

#### Scenario: Unknown user has no bundle
- **WHEN** the `sub` has no registered device
- **THEN** the response is 404

### Requirement: Last-resort Kyber prekey
Each bundle SHALL carry one signed last-resort Kyber (ML-KEM-1024) prekey, generated on the device, stored with the bundle and replaced when the bundle is republished.

#### Scenario: Kyber prekey is stored with the bundle
- **WHEN** a bundle is published
- **THEN** its Kyber prekey is stored

#### Scenario: Republishing replaces the Kyber prekey
- **WHEN** the device republishes
- **THEN** exactly one Kyber prekey row remains

#### Scenario: Malformed Kyber key is rejected
- **WHEN** the Kyber public key has the wrong length
- **THEN** the response is 400

#### Scenario: Generated Kyber prekey is signed
- **WHEN** the device generates its Kyber prekey
- **THEN** its signature verifies against the identity key
