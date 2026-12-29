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
| `cloak.messages.outbound` | server (`KafkaMessagePublisherAdapter`, from the outbox) | server (`cloak-server`, `OutboundMessageConsumer`) | recipient `sub` |
| `cloak.messages.receipts` | — (Slice 8) | — | recipient `sub` |
| `cloak.messages.dlq` | server (`DeadLetterRecoverer`, records it could not decode or deliver) | — | original key |

## Project notes

- **Adopted, not scaffolded.** Topics are created by `create-topics.sh` (12 partitions for message topics, 1 for the
  DLQ, replication 1 locally), not Keel's `topics.sh`; the Avro schemas live in `server/src/main/avro/`, not
  `queue/schemas/`. The Schema Registry is on host port **8085** (8081 is Keycloak). Until roadmap R4 moves topics and
  schemas to code with a schema-history check, the server also creates the outbound and dead-letter topics
  at startup (`KafkaTopicsConfig`, same settings) and registers schemas on its first send.
- **Where Keel's block above does not hold yet:** `topics.sh`, `schemas/`, `lib/topics-lib.sh`, `runbooks/` and the
  `setup` / `ready` services do not exist, so its topic and schema commands fail; `create-topics.sh` (run by
  `./dev.sh up`) is the source of topics. Dead letters go to one shared
  `cloak.messages.dlq`, not `<topic>.dlq`. Ports 9092 and 8085 bind `127.0.0.1` only (CI runs
  `scripts/check-loopback-ports.py`).
- **No ciphertext.** A record names a stored message: message id, recipient `sub`, device number. The consumer reads the
  message from the database. The key is the recipient `sub`; headers carry trace context and, on a dead letter, where it
  came from and the error's class, never a `sub`. Nothing derived from plaintext in values, keys, headers,
  topic names or schemas, and no record values in logs.
- **Partition by recipient `sub`:** a recipient's records are read in the order they were published. That is normally
  the order the messages were stored, but a newer message can overtake one whose send failed. Multi-device fan-out
  resolves devices downstream.
- **Retention:** outbound 1 hour in 10-minute segments, dead letters 7 days in daily segments, because records say who
  received a message and when. `create-topics.sh` and the server also set this on topics that exist.
- **At-least-once:** the consumer skips a message that is no longer stored or was made for replaced keys; otherwise a
  second record delivers it again, and the client has to skip an id it has stored (the app does, and confirms it
  again). A record that fails three times goes to `cloak.messages.dlq`, one that cannot be decoded at once. While the
  database or the Schema Registry is down it waits, and also after a lock or statement timeout, a deadlock or a
  serialization failure in the database, for as long as Kafka keeps it (about 1 hour); after that the backlog brings the
  message.
- **The server's producer** sends with `acks=all`, idempotence on, `max.block.ms` 5000, `delivery.timeout.ms`
  30000 and `request.timeout.ms` 10000. Its sends are awaited: an outbox row (`message_outbox`) is
  deleted only once Kafka has confirmed the record, and a failed send is tried again. A failure is logged by topic and
  cause, never its key or value.
