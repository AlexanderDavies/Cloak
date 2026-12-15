# platform Specification

- **Last changed by:** changes/archive/2026-06-10-walking-skeleton

## Purpose
The server's API conventions every capability shares: who the caller is (a Keycloak access token for the `cloak-api` audience, validated locally through JWKS), the response envelope `{data, errors, traceId}` on every REST response including errors, and error codes that never echo request content.

## Requirements
### Requirement: Authenticated caller
The server SHALL accept a REST request only with a valid Keycloak access token for the `cloak-api` audience, and SHALL take the acting user from the token's `sub`.

#### Scenario: Valid token identifies the caller
- **WHEN** a request to `GET /v1/me` carries a valid token
- **THEN** the response is 200 with the token's `sub` in `data`

#### Scenario: Missing token is unauthorized
- **WHEN** a request carries no token
- **THEN** the response is 401 with an `UNAUTHORIZED` error envelope

#### Scenario: Forbidden request gets a forbidden envelope
- **WHEN** an authenticated caller is denied access
- **THEN** the response is 403 with a `FORBIDDEN` error envelope

### Requirement: Response envelope
The server SHALL wrap every REST response, success or error, in `{data, errors, traceId}`.

#### Scenario: Success carries data and no errors
- **WHEN** a handler returns a value
- **THEN** the envelope has `data` set, `errors` null and the request's `traceId`

#### Scenario: Unknown path returns a not-found envelope
- **WHEN** an authenticated request names a path that does not exist
- **THEN** the response is 404 with a `NOT_FOUND` error envelope

### Requirement: Safe error mapping
The server SHALL map each failure to a stable error code and status, and SHALL never put request content, upstream bodies or exception details in an error.

#### Scenario: Invalid field is reported per field
- **WHEN** a request body fails validation
- **THEN** the response is 400 with one `VALIDATION_ERROR` per invalid field

#### Scenario: Malformed body is rejected
- **WHEN** a request body cannot be parsed
- **THEN** the response is 400 `MALFORMED_REQUEST`

#### Scenario: Unsupported method is rejected
- **WHEN** a path is called with a method it does not support
- **THEN** the response is 405 `METHOD_NOT_ALLOWED`

#### Scenario: Unexpected failure hides its details
- **WHEN** a handler throws an unexpected exception
- **THEN** the response is 500 with a generic message and no exception detail

### Requirement: Caller identity in the app
The app SHALL read the signed-in user's `sub` from the access token and SHALL treat a malformed token as having no user.

#### Scenario: Subject is read from the token
- **WHEN** the app decodes a valid access token
- **THEN** it yields the token's `sub`

#### Scenario: Malformed token has no subject
- **WHEN** the app decodes a malformed token
- **THEN** it yields no subject
