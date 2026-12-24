# user-lookup Specification

- **Last changed by:** changes/archive/2026-12-24-app-lock

## Purpose
Finding another user to message by their exact email or username, without exposing a directory: exact match only, no listing or prefix search, and no handle or `sub` in errors.

## Requirements
### Requirement: Exact-match lookup
`GET /v1/users/lookup` SHALL resolve an exact email or username to the user's `sub` and device number, and SHALL return 404 for anything else.

#### Scenario: Exact email resolves
- **WHEN** the handle is a user's exact email
- **THEN** the response is 200 with their `sub` and device number

#### Scenario: Exact username resolves
- **WHEN** the handle is a user's exact username
- **THEN** the response is 200 with their `sub`

#### Scenario: Unknown handle is not found
- **WHEN** no user has the handle
- **THEN** the response is 404 with no handle in the body

#### Scenario: Prefix does not match
- **WHEN** the handle is only a prefix of a user's username
- **THEN** the response is 404

#### Scenario: Unauthenticated lookup is rejected
- **WHEN** the lookup carries no token
- **THEN** the response is 401

### Requirement: Identity provider failures
When Keycloak fails, the lookup SHALL answer 503 for an unavailable dependency and 502 for a rejected call, without Keycloak's response body.

#### Scenario: Keycloak server error is unavailable
- **WHEN** Keycloak answers a server error
- **THEN** the response is 503 `DEPENDENCY_UNAVAILABLE` without Keycloak's body

#### Scenario: Keycloak client error is rejected upstream
- **WHEN** Keycloak rejects the call
- **THEN** the response is 502 `UPSTREAM_REJECTED` without Keycloak's body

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
