## ADDED Requirements
### Requirement: App connection
While it is in the foreground with messaging set up, the app SHALL keep one connection for all chats. When it is lost, the app SHALL connect again by itself, waiting longer after each failure up to 30 seconds, and at once when the network returns, the app comes to the front or the user signs in again. It SHALL treat a connection that does not answer a check as lost.

#### Scenario: One connection serves every chat
- **WHEN** the user moves between the conversation list and several chats
- **THEN** the app uses one connection

#### Scenario: Lost connection comes back
- **WHEN** the connection is lost while the app is open
- **THEN** the app connects again without the user doing anything

#### Scenario: Network return reconnects at once
- **GIVEN** the app is waiting before its next attempt
- **WHEN** the network returns
- **THEN** it connects at once

#### Scenario: Silent connection is replaced
- **WHEN** an open connection does not answer a check
- **THEN** the app treats it as lost and connects again

#### Scenario: Disconnection shows quietly
- **WHEN** the app has been disconnected for 3 seconds
- **THEN** the conversation list and an open chat show "Connecting…" until it is connected
- **AND** no error asks the user to reopen anything

#### Scenario: Connection closes in the background
- **WHEN** the app goes to the background
- **THEN** messages being tried get their result in the time iOS allows, and the connection closes

### Requirement: Outgoing queue
The app SHALL save each message before sending it and keep it queued until it is sent or not sent, also across relaunches. It SHALL send each contact's messages one at a time in the order written, and one contact's messages SHALL NOT wait for another's. Waiting without a connection SHALL NOT count as a try.

#### Scenario: Offline message waits
- **WHEN** the user sends a message while there is no connection
- **THEN** it shows "Waiting to send", and it is sent once the app is connected

#### Scenario: Waiting uses no tries
- **GIVEN** a message has waited through many failed connection attempts
- **WHEN** the app connects
- **THEN** the message still has all its tries

#### Scenario: Queue survives a relaunch
- **WHEN** the app is closed with messages waiting or being sent, and opened again within 24 hours
- **THEN** they are sent in the order written

#### Scenario: Quick messages keep their order
- **WHEN** the user sends several messages quickly, to a new contact or a known one
- **THEN** they reach the server in the order written

#### Scenario: Other contacts do not wait
- **WHEN** a message to one contact is being tried again
- **THEN** messages to other contacts go out

### Requirement: Trying again
While connected, the app SHALL try a failing message up to 5 times over about a minute, with growing gaps and the same id, and then mark it not sent. It SHALL mark a message not sent 24 hours after it was written, or after the user last sent it again. The user SHALL be able to send an unsent message again, unless the server rejected it or it is too long.

#### Scenario: Missing receipt is tried again
- **WHEN** no receipt arrives within 10 seconds on a working connection
- **THEN** the message is sent again with the same id

#### Scenario: Fifth failure marks it not sent
- **WHEN** the fifth try fails
- **THEN** the message shows "Not sent" with "Try again"
- **AND** the contact's next message goes out

#### Scenario: Lost connection is not a try
- **WHEN** a receipt is missing because the connection turns out to be lost
- **THEN** the message waits for the next connection and the try does not count

#### Scenario: Server closing the connection is a try
- **WHEN** the server closes the connection while a message is unanswered, without saying that it cannot store messages for now
- **THEN** that counts as a failed try

#### Scenario: Server that cannot store uses no tries
- **WHEN** the server closes the connection because it cannot store messages for now
- **THEN** the message waits for the next connection and the try does not count

#### Scenario: Keys the server cannot hand out use no tries
- **WHEN** the server cannot hand out a contact's keys for now
- **THEN** the message waits, the keys are asked for again after a growing wait, and the try does not count

#### Scenario: Message expires after 24 hours
- **WHEN** a message has waited for 24 hours, with the app open or closed
- **THEN** it shows "Not sent" with "Try again" and is not sent by itself

#### Scenario: User sends it again
- **WHEN** the user taps "Try again"
- **THEN** the message moves to the end of the chat with the current time, for both people
- **AND** it is sent with the same id, 5 new tries and 24 new hours

#### Scenario: Automatic try keeps the time
- **WHEN** a message is sent after waiting or trying again by itself
- **THEN** it keeps the time it was written

#### Scenario: Rejected message offers no new try
- **WHEN** the server rejects a message
- **THEN** it shows "Not sent" at once, without "Try again"

### Requirement: Message length
The app SHALL NOT send a message whose payload before encryption is larger than 40,000 bytes, and every message within that limit SHALL fit in one 64 KB frame.

#### Scenario: Too long a text cannot be sent
- **WHEN** the text in the field is over the limit
- **THEN** Send is disabled and a line says that the message is too long

#### Scenario: Shortened text can be sent
- **WHEN** the user shortens it to the limit
- **THEN** Send is enabled and the line is gone

#### Scenario: Longest first message fits
- **WHEN** a message at the limit is the first to a new contact
- **THEN** its frame is no larger than 65,536 bytes

## MODIFIED Requirements
### Requirement: One bundle fetch per session
The app SHALL fetch a recipient's bundle only when it has no session with them that it can send on, once even under concurrent sends. A session that the recipient has never answered SHALL count as none once it is 30 days old.

#### Scenario: Concurrent first sends fetch once
- **WHEN** two first messages are sent at once
- **THEN** the bundle is fetched once

#### Scenario: Existing session is reused
- **WHEN** a session already exists
- **THEN** sending fetches no bundle

#### Scenario: Unanswered session gets new keys
- **GIVEN** a session that the recipient has never answered and that is more than 30 days old
- **WHEN** the user sends a message
- **THEN** the bundle is fetched once, and the message is sent in a new session

### Requirement: Sending after a contact's keys change
When a queued message is refused because the recipient's keys changed, the app SHALL fetch their new keys, start a new session and send the message again with the same id. A refusal SHALL NOT count as a failed try, but a message refused again straight after new keys were fetched SHALL be marked not sent. The app SHALL do the same, within the same limits, when the stored identity key is not the one the session uses. The user SHALL NOT need to do anything.

#### Scenario: Refused message is sent again
- **WHEN** a message is refused because the recipient's keys changed
- **THEN** it is sent again with the new keys and the same id, and the recipient can open it

#### Scenario: Refused after leaving the chat
- **WHEN** a message is refused after the user has left the chat
- **THEN** it is still sent again with the new keys

#### Scenario: Several waiting messages keep their order
- **GIVEN** several messages are waiting for a contact whose keys changed
- **WHEN** the first is refused
- **THEN** the new keys are fetched once and the messages go out in their original order

#### Scenario: Second refusal fails the message
- **WHEN** a message sent again with new keys is refused again
- **THEN** it shows "Not sent" with "Try again"

#### Scenario: Unavailable new keys are tried again
- **WHEN** the new keys cannot be fetched while connected, and the server does not say that it cannot answer for now
- **THEN** that counts as a failed try, and the message is tried again

#### Scenario: Forged new keys are not trusted
- **WHEN** the new bundle's signatures do not verify
- **THEN** the message is not sent with them, and the contact's stored key and session are unchanged

#### Scenario: Stored key differs from the session
- **GIVEN** a contact whose stored identity key is not the one their session uses
- **WHEN** the user sends them a message
- **THEN** the new keys are fetched once, and the message is sent with them
