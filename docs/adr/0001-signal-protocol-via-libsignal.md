# 0001 — Signal Protocol (PQXDH + Double Ratchet) via libsignal

- **Status:** accepted
- **Date:** 2026-06-08 (PQXDH: 2026-06-27)
- **Related spec(s):** docs/specs/changes/archive/2026-06-20-slice-1-onboarding-keys,
  docs/specs/changes/archive/2026-06-27-slice-2-x3dh, docs/specs/changes/archive/2026-07-29-slice-3-double-ratchet-history

## Context
Cloak's product is end-to-end encryption; rolling custom crypto is forbidden (root `CLAUDE.md` invariant 5).
LibSignalClient 0.96.2's `PreKeyBundle` requires a Kyber prekey: there is no X3DH-only path.

## Options considered
1. libsignal (Signal's audited library): X3DH/PQXDH + Double Ratchet, maintained, the reference implementation.
2. A libsodium-based scheme of our own: more control, but custom protocol work — refused by the invariant.

## Decision
The client uses libsignal for session setup (PQXDH: X3DH plus a last-resort signed ML-KEM-1024 Kyber prekey) and the
Double Ratchet. The server distributes public prekey bundles only and never verifies signatures (the receiving client
does, at session setup). One-time Kyber prekeys, replenishment and rotation are Slice 9 and additive to the bundle.

## Consequences
libsignal is not consumable through SwiftPM, so the app uses CocoaPods (ADR 0004). The initial handshake secret is
protected against harvest-now-decrypt-later; the ongoing ratchet stays classical. `docs/ENCRYPTION.md` explains it.
