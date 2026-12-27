# Cloak — Queue (Kafka)

Single-node Apache Kafka (KRaft mode) + Confluent Schema Registry, run as Docker containers. Tells the server which stored messages to deliver live. Record values are **Avro** and name a message; they hold neither its ciphertext nor plaintext. A recipient who is offline fetches messages from the server's database, not from here.

## Prerequisites

- Docker

## Run locally

From the repo root (starts the infra stack and creates topics):

```bash
./dev.sh up
```

Or queue-only, from this folder:

```bash
docker compose up -d   # starts Kafka (localhost:9092) + Schema Registry (localhost:8085)
./create-topics.sh     # creates the Cloak topics, or updates their settings
docker compose down     # stop
```

Both ports bind `127.0.0.1` only, so nothing on the network can reach the broker or the registry.

Record values are Avro; schemas are managed by the Schema Registry at `http://localhost:8085`. See [`CLAUDE.md`](CLAUDE.md) → Serialization.

## Topics

Defined in [`create-topics.sh`](create-topics.sh), keyed by the recipient's `sub`. The server also creates the outbound
and dead-letter topics at start, with the same settings (`KafkaTopicsConfig`): change both together.

| Topic | Purpose | Kept for | Segments |
|-------|---------|----------|----------|
| `cloak.messages.outbound` | Stored messages to deliver live | 1 hour | 10 minutes |
| `cloak.messages.receipts` | Delivery / read receipts back to senders (not used yet) | Kafka's default, 7 days | Kafka's default |
| `cloak.messages.dlq` | Dead letters: records that could not be decoded or delivered | 7 days | 1 day |

**What a record holds:** the message id, the recipient's `sub` (also the key) and the device number. The consumer reads
the message itself from the database. Records still say who received a message and when, so they are kept briefly.
Kafka deletes whole segments only, so a record can outlive the time above by up to about one segment.

**Topics that already exist:** `create-topics.sh` can be run again at any time. It leaves an existing topic's records and
partitions alone and sets its retention and segments to the values above. The server does the same at start.

**Dead letters:** a record that cannot be decoded is moved to `cloak.messages.dlq` at once, any other after three failed
tries. While the database or the Schema Registry is down, records wait instead, for as long as Kafka keeps them: about
1 hour. A dead letter keeps the original key and value; its headers add where it came from and the class of the error.
Either way the message stays in the server's database, so the recipient still gets it with the next backlog fetch.

## Architecture & conventions

See [`CLAUDE.md`](CLAUDE.md) for keying/ordering, delivery semantics (at-least-once: a message can be delivered twice), and privacy guardrails.
