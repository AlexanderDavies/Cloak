# Slice 3 — Double Ratchet conversation and history — Design

- **Status:** Archived 2026-12-15 (approved 2026-07-29; built before Keel, converted at adoption)
- **Version:** 1.0
- **Date:** 2026-07-29
- **Branch:** `feature/slice-3-double-ratchet-history`
- **Roadmap feature:** 3 (docs/specs/roadmap.md)
- **Builds on:** `changes/archive/2026-06-27-slice-2-x3dh`
- **Capabilities:** new `message-history` · modified `messaging`
- **Contracts:** `docs/contracts/slice3-message-envelope.md` (adds `conversationId`), `slice3-message-history.md` (new)

## Why
Slice 2 proved one round trip. A real conversation needs per-message ratcheting, history that survives a relaunch,
a conversation list, out-of-order tolerance, and a way to catch up on messages missed while a thread was closed.

## What changes
- Conversation ids, frame validation and persisted routing fields — see [`specs/messaging/spec.md`](specs/messaging/spec.md)
- The backlog endpoint, backlog sync, local history and the conversation list — see [`specs/message-history/spec.md`](specs/message-history/spec.md)
- Flyway V4: drops the always-null `encrypted_message.device_id`; adds `conversation_id`, device numbers and `message_type`
- Payload `MessageContent { sentAt, text }` encrypted as the Signal plaintext; thread day separators and status labels

## Goals / Non-goals / Anti-goals
- **Goals:** back-and-forth conversation; history restored offline on relaunch; missed messages caught up.
- **Non-goals:** durable in-order delivery and retry (Slice 4); delivered and read receipts (Slice 8).
- **Anti-goals:** decrypting a message twice; a server timestamp shown to the user; a global message counter visible to clients.

## Locked decisions

| Decision | Choice | Alternatives considered | Why |
|----------|--------|-------------------------|-----|
| History source of truth | Local plaintext in SQLCipher | re-fetch from the server | the ratchet deletes message keys: decrypt once |
| Backlog | Stateless `GET /v1/messages`, keyset on `(created_at, id)` | a global `bigserial` | a visible counter leaks volume |
| Conversation id | SHA-256 of sorted member `sub`s, carried and validated | server-assigned ids | both sides compute it; extends to groups |
| Display order | Sender's `sentAt` inside the payload | server time | timing stays encrypted |
| Status | Sending → Sent → Failed, local | receipts now | receipts are Slice 8 |

## Component map
- **server** — `MessageHistoryController` → `FetchMessageHistoryUseCase`; `RouteMessageUseCase` validates the conversation id.
- **db** — V4.
- **app** — `BacklogSync`, GRDB message repository and cursor, conversation list, thread timeline.

## Testing
- **Automated:** backlog integration tests (order, ties, settle window, scope); Swift Testing for sync, repository and view models.
- **Manual acceptance:** chat both ways, kill and relaunch offline (history shown), send while the peer's thread is closed (caught up).

## Builder's discretion
The settle window's length; day-label formatting details within the design system.

## Amendments

| Date | Version | Change |
|------|---------|--------|
| 2026-12-15 | 1.0 | Converted to Keel at adoption. The pre-Keel design is `pre-keel-design.md`. |
