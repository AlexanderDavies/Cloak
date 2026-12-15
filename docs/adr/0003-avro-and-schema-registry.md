# 0003 — Avro records with Confluent Schema Registry

- **Status:** accepted
- **Date:** 2026-06-10
- **Related spec(s):** docs/specs/changes/archive/2026-06-10-walking-skeleton

## Context
Kafka carries the message envelope between server instances; its shape must evolve safely, and its `ciphertext`
must stay opaque.

## Options considered
1. Avro values + Confluent Schema Registry, schemas in the repo and registered by the build: governed evolution;
   Apicurio is a compatible swap.
2. JSON values without a registry: simpler, no compatibility checking.

## Decision
Record values are Avro (`server/src/main/avro/`), keys are plain strings (recipient `sub`), and registry use stays
behind the standard serdes. The `ciphertext` field is `bytes` the server never inspects.

## Consequences
The registry runs locally on host port 8085. Keel's `keel-kafka` keeps schemas in `queue/schemas/` with a
compatibility check in CI; moving there is a roadmap row.
