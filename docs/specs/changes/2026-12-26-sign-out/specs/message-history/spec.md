## MODIFIED Requirements
### Requirement: Backlog sync
The app SHALL decrypt each backlog message once, persist it, and advance its cursor; it SHALL skip and count a message that cannot be decrypted, and stop without advancing when persisting fails. After the first completed sync on a new install, or after a sign-out, it SHALL say, once, when messages for earlier keys were left out.

#### Scenario: Backlog is decrypted, persisted and the cursor advanced
- **WHEN** the backlog has new messages
- **THEN** each is decrypted, persisted and the cursor advances

#### Scenario: Stored message is not decrypted again
- **WHEN** a backlog message is already stored
- **THEN** it is skipped without decrypting and the cursor advances

#### Scenario: Undecryptable message is skipped
- **WHEN** a backlog message cannot be decrypted
- **THEN** it is skipped, counted and sync continues

#### Scenario: Persist failure stops sync
- **WHEN** persisting a decrypted message fails
- **THEN** sync stops and the cursor does not advance

#### Scenario: User is told how many were skipped
- **WHEN** sync skipped undecryptable messages
- **THEN** the conversation list tells the user how many

#### Scenario: Earlier messages are explained once
- **WHEN** the first completed sync on a new install, or after a sign-out, reports messages for earlier keys
- **THEN** the conversation list says messages from before the sign-in on this iPhone can't be shown
- **AND** later launches do not say it again
