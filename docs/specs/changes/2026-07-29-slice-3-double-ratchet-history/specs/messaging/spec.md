## ADDED Requirements
### Requirement: Conversation identity
A 1:1 conversation's id SHALL be the SHA-256 hex of its two members' sorted `sub`s, computed the same way by the server and the app.

#### Scenario: Server derives an order-independent id
- **WHEN** the server derives the id for two `sub`s in either order
- **THEN** it is the SHA-256 of the sorted pair

#### Scenario: App derives the same id
- **WHEN** the app derives the id for the same pair
- **THEN** it matches the server's

### Requirement: Frame validation
The server SHALL drop a frame whose conversation id does not match its sender and recipient, or whose message type is unsupported, without persisting or delivering it.

#### Scenario: Mismatched conversation id is dropped
- **WHEN** a frame's conversation id does not match its two members
- **THEN** it is neither persisted nor delivered

#### Scenario: Unsupported message type is dropped
- **WHEN** a frame has an unsupported message type
- **THEN** it is neither persisted nor delivered

### Requirement: Routing fields persisted
The server SHALL persist each message's routing fields (conversation id, sender and recipient device numbers, message type) with its ciphertext.

#### Scenario: Routing fields read back
- **WHEN** a message is persisted and read back
- **THEN** its routing fields are the ones sent
