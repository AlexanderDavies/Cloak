# Architecture Decision Records

Specs are the decision log for anything a feature owns. Use an ADR only for decisions that **span features or
components** or outlive any one spec (e.g. "local JWKS validation instead of introspection", "Avro + Schema
Registry for Kafka", "modular SwiftPM packages for layering").

File: `NNNN-<kebab-title>.md`, numbered in order, never renumbered. A reversed decision gets a new ADR that
supersedes the old one; the old one is marked, not deleted.

## Template

```markdown
# NNNN — <Title>

- **Status:** proposed | accepted | superseded by NNNN
- **Date:** YYYY-MM-DD
- **Related spec(s):** docs/specs/changes/…

## Context
<The forces at play and the constraint that forces a choice.>

## Options considered
1. <Option> — <pros / cons>
2. <Option> — <pros / cons>

## Decision
<What we chose, stated as a rule.>

## Consequences
<What gets easier, what gets harder, what we must now do, and when to revisit.>
```

## Index

| ADR | Title | Status |
|-----|-------|--------|
| [0001](0001-signal-protocol-via-libsignal.md) | Signal Protocol (PQXDH + Double Ratchet) via libsignal | accepted |
| [0002](0002-local-jwks-token-validation.md) | Local JWKS token validation, not introspection | accepted |
| [0003](0003-avro-and-schema-registry.md) | Avro records with Confluent Schema Registry | accepted |
| [0004](0004-ios-dependencies-through-cocoapods.md) | iOS: libsignal and GRDB/SQLCipher through CocoaPods | accepted |
| [0005](0005-ios-architecture-from-keel-ios.md) | iOS architecture: Keel's keel-ios guide replaces Cloak's own | accepted |
| [0006](0006-postgres-18-with-three-roles.md) | Postgres 18 with owner, app and monitor roles | accepted |
