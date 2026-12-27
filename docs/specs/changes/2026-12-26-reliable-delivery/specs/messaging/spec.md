## MODIFIED Requirements
### Requirement: Persist then publish
The server SHALL store a routed message together with a record that it is still to be published, then publish an Avro record that names the message to `cloak.messages.outbound`, keyed by the recipient's `sub`. The record SHALL NOT contain the ciphertext. The server SHALL try again until Kafka has confirmed it, or the message has been deleted.

#### Scenario: Published record is keyed by recipient
- **WHEN** a message is routed
- **THEN** an Avro record keyed by the recipient's `sub` is published to `cloak.messages.outbound`
- **AND** it does not contain the ciphertext

#### Scenario: Kafka outage delays live delivery only
- **GIVEN** Kafka is unreachable
- **WHEN** a message is sent
- **THEN** it is stored and accepted
- **AND** it is published once Kafka is back

#### Scenario: Server stop before publishing
- **WHEN** the server stops after storing a message and before publishing it
- **THEN** the message is published after the restart

### Requirement: Live delivery
The server SHALL deliver the stored copy of each published message to every open session of its recipient, stamped with the sender's `sub`, unless it is no longer stored or was made for an identity key the recipient has since replaced, and one failing session SHALL NOT stop delivery to the others. A published record that keeps failing SHALL be moved to `cloak.messages.dlq` and SHALL NOT stop the records after it. While the database or the Schema Registry is unreachable, delivery SHALL wait instead.

#### Scenario: Recipient's open session receives the message
- **WHEN** Alice sends Bob a message while Bob is connected
- **THEN** Bob's session receives it with Alice's `sub` stamped by the server

#### Scenario: Closed session is skipped
- **WHEN** one of the recipient's sessions has closed
- **THEN** delivery skips it

#### Scenario: Failing session does not block others
- **WHEN** sending to one session fails
- **THEN** the recipient's other sessions still receive the message

#### Scenario: Saved message is not delivered again
- **WHEN** a published record is read again after the recipient's device confirmed the message
- **THEN** it is not delivered

#### Scenario: Message for replaced keys is not delivered
- **WHEN** a published message was made for an identity key the recipient has since replaced
- **THEN** it is not delivered

#### Scenario: Outage delays delivery
- **WHEN** the database is unreachable while published records are being read
- **THEN** they are delivered once it is back, and none is moved to `cloak.messages.dlq`

#### Scenario: Failing record is set aside
- **WHEN** handling a published record fails on every try
- **THEN** it is moved to `cloak.messages.dlq` and the next record is delivered

#### Scenario: Undecodable record is set aside
- **WHEN** a published record cannot be decoded
- **THEN** it is moved to `cloak.messages.dlq` without being tried again, and the next record is delivered

## ADDED Requirements
### Requirement: Repeated messages
The server SHALL treat a message with the id, sender and recipient device of a stored one as the same message: it SHALL keep the stored copy, answer "accepted" and not publish it again. It SHALL replace the stored copy when that was made for an identity key the recipient has since replaced and the new one names the current key. It SHALL reject a message whose id is stored for another sender, recipient or recipient device.

#### Scenario: Repeated message is accepted once
- **WHEN** a client sends a stored message again with the same id
- **THEN** its connection receives an accepted receipt, and the stored copy is unchanged and not published again

#### Scenario: Repeats at the same moment
- **WHEN** one message is sent on two connections at the same moment
- **THEN** both receive an accepted receipt and one copy is stored

#### Scenario: Repeat made for new keys replaces the old copy
- **GIVEN** a stored message made for an identity key the recipient has since replaced
- **WHEN** its sender sends it again, made for the current key
- **THEN** the new copy replaces the old one, and is delivered

#### Scenario: Another sender's id is rejected
- **WHEN** a client sends a message with the id of another sender's stored message
- **THEN** it receives a rejected receipt and the stored message is unchanged

### Requirement: Message size
The server SHALL accept message frames of up to 64 KB.

#### Scenario: Long message is delivered
- **WHEN** a client sends a valid frame of 64 KB
- **THEN** it is stored and delivered, and the connection stays open
