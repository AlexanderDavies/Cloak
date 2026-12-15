# Walking skeleton — Design

- **Status:** Archived 2026-12-15 (approved 2026-06-08; built before Keel, converted at adoption)
- **Version:** 1.0
- **Date:** 2026-06-10
- **Branch:** `feature/phase-0-*`
- **Roadmap feature:** 0 (docs/specs/roadmap.md)
- **Builds on:** —
- **Capabilities:** new `platform` · new `messaging`
- **Contracts:** `docs/contracts/README.md` (the seam; Phase 0's opaque envelope was superseded by `slice2-message-envelope.md`)

## Why
Every later slice needs the whole system wired end to end with its quality gates on. Building the thinnest path
first (sign in, send an opaque payload, deliver it) proves the wiring before any real cryptography or feature.

## What changes
- The API conventions: token validation through JWKS, the `{data, errors, traceId}` envelope, safe error mapping — see [`specs/platform/spec.md`](specs/platform/spec.md)
- The message path: authenticated `/ws` ingest, ciphertext persisted as opaque bytes, published to Kafka as Avro keyed by recipient, delivered live — see [`specs/messaging/spec.md`](specs/messaging/spec.md)
- Server quality gates (Spotless, Checkstyle, JaCoCo ≥ 90 %, an `integrationTest` source set on Testcontainers), Flyway reading `db/migrations`, and the `docs/contracts/` seam
- The iOS skeleton: XcodeGen, SwiftLint strict, the coverage gate, AppAuth sign-in (PKCE) against Keycloak

## Goals / Non-goals / Anti-goals
- **Goals:** two seeded users exchange an opaque payload through Keycloak → server → Postgres → Kafka → WebSocket; every gate runs in CI from the first commit.
- **Non-goals:** real encryption (Slices 1–3), offline delivery (Slice 4), multi-device (Slice 5).
- **Anti-goals:** any plaintext on the server; a mocked socket or broker standing in for the real thing in integration tests.

## Locked decisions

| Decision | Choice | Alternatives considered | Why |
|----------|--------|-------------------------|-----|
| E2EE protocol | Signal Protocol via libsignal (ADR 0001) | a custom libsodium scheme | no custom crypto; audited |
| Token validation | Local JWKS (ADR 0002) | introspection per request | off the hot path of a WebSocket hub |
| Kafka records | Avro + Schema Registry, keyed by recipient `sub` (ADR 0003) | JSON, no registry | governed evolution; per-recipient order |
| Order of work | Walking skeleton first, then vertical slices | build components separately | proves wiring and gates before features |

## Component map
- **server** — gates, JWKS resource server, `/ws` handler → `RouteMessageUseCase` → JPA + Kafka; consumer → session registry.
- **db** — Flyway V1: `device`, `encrypted_message` (ciphertext `bytea`).
- **queue** — Kafka (KRaft) + Schema Registry; `create-topics.sh` (`cloak.messages.outbound`, `.receipts`, `.dlq`).
- **iam** — realm `cloak`, clients `cloak-ios` (PKCE) and `cloak-api` (audience), seed and test users.
- **app** — XcodeGen target, AppAuth sign-in, envelope send/receive against mocks.

## Testing
- **Automated:** server integration tests on Testcontainers (Postgres, Kafka, Schema Registry, Keycloak); iOS Swift Testing against mocks; every scenario in the deltas is tagged.
- **Manual acceptance:** two simulators signed in as the seed users exchange a payload; Postgres and Kafka hold only ciphertext.

## Builder's discretion
Package layout inside the hexagonal shape; the iOS module split (deferred, see ADR 0005).

## Amendments

| Date | Version | Change |
|------|---------|--------|
| 2026-12-15 | 1.0 | Converted to Keel at adoption. The pre-Keel design is `pre-keel-design.md` (the MVP roadmap, Phase 0 and the locked decisions); the deltas describe the behaviour that still holds; Phase 0's UUID `deviceId` envelope was replaced in Slice 2. |
