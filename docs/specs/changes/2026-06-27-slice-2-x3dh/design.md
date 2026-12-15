# Slice 2 — first real encrypted message (PQXDH) — Design

- **Status:** Archived 2026-12-15 (approved 2026-06-27; built before Keel, converted at adoption)
- **Version:** 1.2
- **Date:** 2026-06-27
- **Branch:** `feature/slice-2-x3dh`
- **Roadmap feature:** 2 (docs/specs/roadmap.md)
- **Builds on:** `changes/archive/2026-06-20-slice-1-onboarding-keys`
- **Capabilities:** new `user-lookup` · modified `device-keys` · modified `messaging`
- **Contracts:** `docs/contracts/slice2-user-lookup.md`, `slice2-prekey-bundle.md` (new); `slice2-message-envelope.md` (replaces Phase 0's, compatible: no)

## Why
Retire the opaque-blob placeholder: a sender finds a recipient, fetches their bundle, establishes a Signal session
and sends a genuinely end-to-end encrypted message that the recipient decrypts. One real round trip.

## What changes
- Exact-match user lookup — see [`specs/user-lookup/spec.md`](specs/user-lookup/spec.md)
- Bundle fetch with an atomic one-time-prekey claim, and the mandatory Kyber prekey — see [`specs/device-keys/spec.md`](specs/device-keys/spec.md)
- Session establishment, encrypt and decrypt on the device, one bundle fetch per session — see [`specs/messaging/spec.md`](specs/messaging/spec.md)
- Flyway V3: `kyber_prekey`. The envelope gains `messageType` and integer device numbers.

## Goals / Non-goals / Anti-goals
- **Goals:** two users exchange a real E2EE message both ways; the server sees only ciphertext and routing fields.
- **Non-goals:** persisted history, many-message ratcheting, out-of-order handling (Slice 3); multi-device (Slice 5).
- **Anti-goals:** a directory or prefix search; a one-time prekey served twice; a session from a bundle whose signatures fail.

## Locked decisions

| Decision | Choice | Alternatives considered | Why |
|----------|--------|-------------------------|-----|
| Recipient lookup | Exact match by email or username (Keycloak Admin API) | prefix search, contact discovery | no enumeration surface |
| One-time prekey claim | One `UPDATE … FOR UPDATE SKIP LOCKED … RETURNING` | read then mark | race-free in one round trip |
| No prekey left | Bundle without one | refuse | valid X3DH; replenishment is Slice 9 |
| Message type | Explicit `messageType` (2 normal, 3 prekey) | try both decrypt paths | the recipient needs it to pick the path |
| Device addressing | libsignal integer device numbers | Phase 0's UUID | what libsignal addresses |
| Kyber | Mandatory last-resort signed ML-KEM-1024 prekey (PQXDH) | one-time Kyber pool now | LibSignalClient 0.96.2 requires one; a pool needs Slice 9's replenishment |

## Component map
- **server** — `UserLookupController` → `LookupUserUseCase` → Keycloak Admin adapter (`@Retry`, `@CircuitBreaker`); `GET /v1/keys/{sub}` → `FetchPreKeyBundleUseCase`.
- **db** — V3 `kyber_prekey`.
- **app** — `SessionEstablisher`, `MessageCrypto`, lookup and bundle clients, start-conversation and chat screens.

## Testing
- **Automated:** lookup and fetch integration tests, including concurrent fetches; libsignal round trips and tampered signatures in Swift Testing.
- **Manual acceptance:** two simulators exchange a message both ways; no plaintext in Postgres, Kafka or logs.

## Builder's discretion
Rate limiting of lookup (deferred); the chat screen's layout.

## Amendments

| Date | Version | Change |
|------|---------|--------|
| 2026-06-27 | 1.1 | PQXDH amendment: mandatory last-resort Kyber prekey; the original is `pre-keel-pqxdh-amendment.md`. |
| 2026-12-15 | 1.2 | Converted to Keel at adoption. The pre-Keel design is `pre-keel-design.md`. |
