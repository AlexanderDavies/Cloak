# Saved messages (REST)

- **Version:** 1.1
- **Specified by:** docs/specs/capabilities/message-history/spec.md (change: docs/specs/changes/2026-12-26-reliable-delivery/)
- **Feature:** 4
- **Status:** draft
- **Supersedes:** —

## Purpose

A device tells the server which messages it no longer needs from it, and the server deletes its copies. The app calls it
after the messages are committed to its encrypted database, whether they came over `/ws` or from `GET /v1/messages`. It
also lists messages it can never open, once it has told the user. It never lists a message it failed to save.

## Transport

`POST /v1/messages/saved` · auth: bearer (Keycloak, audience `cloak-api`) · safe to repeat, so no `Idempotency-Key`

## Request

| Field | Type | Required | Notes |
|-------|------|----------|-------|
| `deviceId` | integer ≥ 1 | yes | The device number the messages were addressed to (`toDeviceId`) |
| `messageIds` | array of UUID strings | yes | 1 to 200 |

The user is the token's `sub`, never a field. Only copies addressed to that user and `deviceId` are deleted.

## Response

`204 No Content`. Ids that are unknown, already deleted, or addressed to another user or device are ignored, and the
response does not say so.

## Errors

| Status | Code | When |
|--------|------|------|
| 400 | `INVALID_REQUEST` | A field is missing or out of range, or an id is not a UUID. Nothing is deleted |
| 400 | `MALFORMED_REQUEST` | The body cannot be read |
| 401 | `UNAUTHORIZED` | Missing or invalid token |

## Cleartext justification

| Field | Justification |
|-------|---------------|
| `messageIds` | Says which copies to delete; the server already holds these ids |
| `deviceId` | Keeps one device from deleting another's copies |

## Fixtures

- `fixtures/feature4-saved-messages-request.json`
- `fixtures/feature4-saved-messages-invalid.json`

## Changelog

| Date | Version | Change | Compatible? |
|------|---------|--------|-------------|
| 2026-12-26 | 1.0 | Initial version | — |
| 2026-12-27 | 1.1 | The 400 code is `INVALID_REQUEST`, as for `PUT /v1/keys`; nothing was built on 1.0 | — |
