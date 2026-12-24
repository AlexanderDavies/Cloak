## MODIFIED Requirements
### Requirement: Start a conversation
The start-conversation screen SHALL look up the entered handle and reach ready, not found or failed. A failure SHALL say whether the device is offline, the sign-in could not be confirmed or the server is unavailable, in fixed text that never carries the underlying error.

#### Scenario: Found handle reaches ready
- **WHEN** the entered handle resolves
- **THEN** the screen reaches ready with the user

#### Scenario: Unknown handle shows not found
- **WHEN** the entered handle does not resolve
- **THEN** the screen shows not found

#### Scenario: Offline lookup says offline
- **WHEN** the device has no network for the lookup
- **THEN** the screen shows failed and says the device is offline

#### Scenario: Refused after renewal says to try again
- **WHEN** the server answers the lookup with 401 again after the sign-in was renewed
- **THEN** the screen shows failed and says the sign-in couldn't be confirmed and to try again in a moment

#### Scenario: Offline renewal says offline
- **WHEN** the lookup needs a renewal and the device has no network
- **THEN** the screen shows failed and says the device is offline

#### Scenario: Unavailable sign-in service says try later
- **WHEN** the lookup needs a renewal and Keycloak is unavailable
- **THEN** the screen shows failed and says the server is unavailable and to try again later

#### Scenario: Unavailable server says try later
- **WHEN** the server answers the lookup with a server error, 502, 503 or 429, or cannot be reached or times out while the device is online
- **THEN** the screen shows failed and says the server is unavailable and to try again later

#### Scenario: Other failure shows a generic failure
- **WHEN** the lookup fails any other way
- **THEN** the screen shows failed with a generic message
