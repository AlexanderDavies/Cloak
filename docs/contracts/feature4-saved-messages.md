# Saved messages (REST)

- **Version:** 1.2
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

## When the device's keys change

When the device registers a new identity key, the client drops every confirmation it has not sent yet, and does not repeat
one that got no answer. A sender may since have replaced a message with a copy made for the new key, under the same id and
the same device number (`slice3-message-envelope.md`, "Repeated messages"). A late confirmation of the old copy would delete
the new one before the device has it. Nothing is lost by dropping them: the server neither delivers nor returns copies made
for the old key, and deletes them after 30 days.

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
| 2026-12-27 | 1.2 | Rule for clients: drop unsent confirmations when the device's keys change. Request and response unchanged | Yes |
