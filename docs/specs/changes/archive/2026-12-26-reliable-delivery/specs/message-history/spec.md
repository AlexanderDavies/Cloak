## ADDED Requirements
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
