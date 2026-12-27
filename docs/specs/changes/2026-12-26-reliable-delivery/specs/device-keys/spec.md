## MODIFIED Requirements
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
