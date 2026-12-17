# Events (Kafka)

<!-- keel:begin kafka -->
The project's Kafka: a single-node broker (KRaft) and Confluent Schema Registry, run locally in Docker for development
only. This folder owns every topic and every message contract; servers wire to it and generate their classes from
`schemas/`. Root `CLAUDE.md` owns invariants, workflow and principles. How a Spring Boot server produces and consumes
lives in `keel-spring-boot:events-and-messaging`.

## What lives here

| Path | Purpose |
|------|---------|
| `docker-compose.yml` | `broker` (pinned Apache Kafka image, no topic auto-creation), `registry` (pinned, `BACKWARD_TRANSITIVE`), the one-shot `setup` and `ready`, which `../dev.sh up` waits on |
| `topics.sh` | **Every topic, as code**: one `topic` line each (partitions, retention, cleanup, key, value schema); project-owned |
| `schemas/` | **One Avro schema per topic value**, the single copy of each contract; subject `<topic>-value` |
| `lib/topics-lib.sh` | Keel-owned (`keel upgrade` replaces it): `check`, `list`, `apply`, `register`, `history-check` |
| `runbooks/` | Consumer lag and dead letters, linked by the `obs` alerts; replaying from `<topic>.dlq` |
| `README.md` | Ports (loopback only), adding a topic and a schema, resetting local data, what production needs |

## Guardrails

1. Topics come only from `topics.sh`; `auto.create.topics.enable` stays false and Keel never deletes a topic.
2. Names `cloak.<domain>.<event>`, lower kebab-case, no `_`; each topic has `<topic>.dlq` unless `--no-dlq`.
3. One schema per topic value in `schemas/`; producers never register; `BACKWARD_TRANSITIVE` everywhere.
4. Add fields with defaults; never rename or retype; a breaking change is a new topic plus a migration.
5. No personal data in keys or headers; schemas mark personal fields; the shortest retention that serves.
6. Host ports bind 127.0.0.1 only; plaintext and unauthenticated, so development only. Images stay pinned.

## Rules: loaded as skills

| Need | Skill |
|------|-------|
| Topics, names, keys, partitions, retention, schemas and their evolution | `keel-kafka:topics-and-schemas` |
| Producers, consumers, delivery, retries, dead letters, ordering, tracing, tests | `keel-kafka:producers-and-consumers` |

## Commands

| Task | Command |
|------|---------|
| Run with the app (creates topics, registers schemas) | `../dev.sh up` |
| Check `topics.sh` and `schemas/` | `sh lib/topics-lib.sh check cloak` |
| List the declared topics | `sh lib/topics-lib.sh list` |
| Re-apply topics and schemas | `docker compose up -d --wait` |
<!-- keel:end kafka -->

## Topics and consumers

Keep this table current as topics and consumers are added.

| Topic | Producer | Consumers (group) | Key |
|-------|----------|-------------------|-----|
| `cloak.messages.outbound` | server (`KafkaMessagePublisherAdapter`, after persisting) | server (`cloak-server`, `OutboundMessageConsumer`) | recipient `sub` |
| `cloak.messages.receipts` | — (Slice 8) | — | recipient `sub` |
| `cloak.messages.dlq` | — (failed deliveries, Slice 4) | — | original key |

## Project notes

- **Adopted, not scaffolded.** Topics are created by `create-topics.sh` (12 partitions for message topics, 1 for the
  DLQ, replication 1 locally), not Keel's `topics.sh`; the Avro schemas live in `server/src/main/avro/`, not
  `queue/schemas/`. The Schema Registry is on host port **8085** (8081 is Keycloak). Until roadmap R4 moves topics and
  schemas to code with a schema-history check, the server also creates its topic at startup and registers schemas on its first send.
- **Where Keel's block above does not hold yet:** `topics.sh`, `schemas/`, `lib/topics-lib.sh`, `runbooks/` and the
  `setup` / `ready` services do not exist, so its topic and schema commands fail; `create-topics.sh` (run by
  `./dev.sh up`) is the source of topics. Consumers do not yet dedupe on message id or dead-letter (roadmap H1).
  Ports 9092 and 8085 bind `127.0.0.1` only (CI runs `scripts/check-loopback-ports.py`).
- **Ciphertext only.** Record values are Avro envelopes whose `ciphertext` is opaque bytes. Keys and headers carry
  only what delivery needs (recipient `sub`, message id); nothing derived from plaintext in values, keys, headers,
  topic names or schemas, and no record values in logs.
- **Partition by recipient `sub`:** per-recipient ordering; multi-device fan-out resolves devices downstream.
- **At-least-once (target, roadmap H1):** consumers dedupe on message id; failures go to `cloak.messages.dlq` once
  retries are exhausted (Slice 4), never dropped. Today a record that fails is logged and skipped.
- **The server's producer** sends with `acks=all`, idempotence on, `max.block.ms` 10000, `delivery.timeout.ms`
  30000 and `request.timeout.ms` 10000. Its sends are not yet awaited (roadmap H1, against
  `keel-kafka:producers-and-consumers` §1 "Failed sends surface"): a send that fails is logged by topic and cause,
  never its key or value.
