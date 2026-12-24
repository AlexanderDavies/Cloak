## ADDED Requirements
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
The chat SHALL show a notice, kept in local history, when the contact's identity key is replaced by one not seen before for that contact. It SHALL say that the contact's security keys changed and that messages they had not received will not arrive.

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

## MODIFIED Requirements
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
