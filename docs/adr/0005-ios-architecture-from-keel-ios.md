# 0005 — iOS architecture: Keel's keel-ios guide replaces Cloak's own

- **Status:** accepted
- **Date:** 2026-12-15 (supersedes the 2026-06-13 iOS architecture guide design)
- **Related spec(s):** none (a guide, not a behaviour change)

## Context
On 2026-06-13 Cloak wrote its own iOS architecture guide (`app/docs/ARCHITECTURE_GUIDE.md`): layered modules
compile-enforced by SwiftPM packages, `@Observable`, Swift 6 strict concurrency, constructor injection, GRDB +
SQLCipher, a `MessageTransport` seam, a `LocalAssistant` AI boundary and Swift Testing against mocks. Keel's
`keel-ios` plugin carries the same guide (it was built from it) as path-scoped skills.

## Options considered
1. Keep Cloak's guide alongside Keel's skills: two sources that drift.
2. Use `keel-ios`'s skills and keep only what is specific to Cloak in `app/CLAUDE.md`.

## Decision
Option 2. The guide and its design and plan are deleted; the encryption, transport and on-device AI boundaries move
to `app/CLAUDE.md` (Project notes); the design system tokens move to `app/docs/DESIGN_SYSTEM.md`. The same holds for
the server: `server/docs/ARCHITECTURE_GUIDE.md` is replaced by `keel-spring-boot`'s skills, its Cloak mapping and
privacy guardrails kept in `server/CLAUDE.md`.

## Consequences
The app does not yet follow the guide's package graph (one target): the roadmap carries the split and the layering
check. Until then, layering is kept by hand.
