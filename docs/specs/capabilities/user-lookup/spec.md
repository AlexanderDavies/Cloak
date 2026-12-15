# user-lookup Specification

- **Last changed by:** changes/archive/2026-06-27-slice-2-x3dh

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
The start-conversation screen SHALL look up the entered handle and reach ready, not found or failed.

#### Scenario: Found handle reaches ready
- **WHEN** the entered handle resolves
- **THEN** the screen reaches ready with the user

#### Scenario: Unknown handle shows not found
- **WHEN** the entered handle does not resolve
- **THEN** the screen shows not found
