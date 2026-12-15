# Slice 1 — onboarding and device keys — Design

- **Status:** Archived 2026-12-15 (approved 2026-06-20; built before Keel, converted at adoption)
- **Version:** 1.2
- **Date:** 2026-06-20
- **Branch:** `feature/slice-1-onboarding-keys`
- **Roadmap feature:** 1 (docs/specs/roadmap.md)
- **Builds on:** `changes/archive/2026-06-10-walking-skeleton`
- **Capabilities:** new `device-keys` · new `onboarding`
- **Contracts:** `docs/contracts/slice1-device-key-bundle.md` (new)

## Why
Real end-to-end encryption needs each device's public keys on the server before anyone can start a session. This
slice gives a new user a branded sign-up and a registered device; sessions and real messages are Slice 2.

## What changes
- Keys generated on the device, private parts kept in SQLCipher, the public bundle published with `PUT /v1/keys` — see [`specs/device-keys/spec.md`](specs/device-keys/spec.md)
- The branded Keycloak login theme with self-registration, and the key setup screen — see [`specs/onboarding/spec.md`](specs/onboarding/spec.md)
- Flyway V2: `signed_prekey`, `one_time_prekey` (`consumed_at`, a partial index of available keys)

## Goals / Non-goals / Anti-goals
- **Goals:** sign up → "Setting up secure keys" → empty conversation list, with the device's public bundle in the registry.
- **Non-goals:** sessions and real messages (Slice 2); prekey replenishment and rotation (Slice 9).
- **Anti-goals:** a private key leaving the device; keys stored outside the encrypted store and Keychain.

## Locked decisions

| Decision | Choice | Alternatives considered | Why |
|----------|--------|-------------------------|-----|
| libsignal on iOS | CocoaPods `LibSignalClient` (ADR 0004) | prebuilt XCFramework | Signal's supported path; SwiftPM unsupported |
| Encrypted persistence | GRDB + SQLCipher | SwiftData; encrypted blob files | encryption at rest with real queries |
| Store scope | Identity, prekey and signed-prekey stores now; sessions in Slice 2 | every store now | only what this slice generates |
| Registry write | `PUT /v1/keys`, idempotent upsert | `POST` per key | republishing is safe |
| One-time prekeys | 100 | fewer, more | Signal's default; one constant |
| Signature check | On the client at session start | on the server | the trust decision belongs on the device |

## Component map
- **server** — `DeviceKeyController` → `RegisterDeviceKeysUseCase` → device-key repository.
- **db** — V2 prekey tables.
- **iam** — `themes/cloak` login theme; self-registration on.
- **app** — key generator, GRDB-backed Signal stores, `DeviceRegistrationService`, setup screen.

## Testing
- **Automated:** registry integration tests on Testcontainers; Swift Testing with real libsignal and temp encrypted databases.
- **Manual acceptance:** register a new user on a simulator; the bundle is in Postgres and no private key is.

## Builder's discretion
Store table layout inside the SQLCipher database; the setup screen's copy.

## Amendments

| Date | Version | Change |
|------|---------|--------|
| 2026-06-27 | 1.1 | PQXDH: the bundle gains a mandatory last-resort Kyber prekey (see `changes/archive/2026-06-27-slice-2-x3dh`). |
| 2026-12-15 | 1.2 | Converted to Keel at adoption. The pre-Keel design is `pre-keel-design.md`. |
