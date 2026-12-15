## ADDED Requirements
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
