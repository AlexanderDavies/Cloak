## ADDED Requirements
### Requirement: Delivery health metrics
The server SHALL export the age of the oldest message still to be published, and counts of failed publishes, dead-lettered records, confirmed messages and expired messages, none of them labelled with a user or message.

#### Scenario: Stuck publishing shows as age
- **WHEN** messages cannot be published
- **THEN** the age of the oldest one grows, and returns to zero once all are published

#### Scenario: Dead-lettered record is counted
- **WHEN** a record is moved to `cloak.messages.dlq`
- **THEN** the dead-letter count goes up
