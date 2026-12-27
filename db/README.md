# Cloak — Database

PostgreSQL 18, run as a Docker container. System of record for **encrypted messages, until their device has saved them,** and the **public-key / device registry**. Stores ciphertext only — the database never holds plaintext. Identity lives in Keycloak (`../iam/`); users are referenced by their Keycloak `sub`.

## Prerequisites

- Docker

## Run locally

From the repo root (starts the whole infra stack and applies migrations):

```bash
./dev.sh up
```

Or DB-only, from this folder:

```bash
docker compose up -d   # starts Postgres on localhost:5432 and runs Flyway migrations
docker compose down    # stop (add -v to also wipe the data volume)
```

Roles (local development only; passwords are not secrets), created once by `initdb/01-roles.sql`:

| Role | Use | Local connection |
|------|-----|------------------|
| `cloak_owner` | Owns the schema; runs Flyway (here and in the server) | `postgresql://cloak_owner:local-only-owner@localhost:5432/cloak` |
| `cloak_app` | The server: DML only, no DDL, no access to `flyway_schema_history` | `postgresql://cloak_app:local-only-app@localhost:5432/cloak` |
| `cloak_monitor` | Telemetry (`pg_monitor` only) | `postgresql://cloak_monitor:local-only-monitor@localhost:5432/cloak` |

**Moving from Postgres 16:** the data volume is new (`pgdata`); the old `cloak-pgdata` volume holds a Postgres 16
cluster that 18 cannot open. Remove it once (`docker volume rm cloak-db_cloak-pgdata`); local data is disposable
pre-release (the device holds the readable history).

## Migrations

Flyway SQL lives in `migrations/`, named `V{n}__{description}.sql`. It is the single source of truth for the schema; the server consumes the same scripts. Migrations are forward-only — fix-forward with a new file, never edit a merged one. V1–V4 were written for Postgres 16 and apply unchanged on 18.7.

| Migration | Description |
|-----------|-------------|
| `V1` | Baseline — `encrypted_message` history table + `device` registry |
| `V2` | Slice 1 — Signal prekey registry: `signed_prekey` and `one_time_prekey` (with `consumed_at` for atomic X3DH consumption) |
| `V3` | Slice 2 — `kyber_prekey` table for ML-KEM-1024 (PQXDH last-resort Kyber key per device) |
| `V4` | Slice 3 — `encrypted_message` gains `conversation_id`, `sender_device_id`, `recipient_device_id`, `message_type`; drops the always-null `device_id`. **Destructive:** truncates `encrypted_message` first (see below) |
| `V5` | `CHECK`s added `NOT VALID`: `owner_sub`, `sender_sub`, `recipient_sub` at most 255 characters; `algorithm` is `CURVE25519`; `registration_id` 1..16383 and not null; `device_number` ≥ 1; `conversation_id` is 64 lowercase hex; `message_type` 2 or 3 |
| `V6` | Validates V5's checks against existing rows (reads and writes go on during the scan) |
| `V7` | `device.registration_id` `SET NOT NULL` (no scan: V6 validated the check), then drops the now-redundant check |
| `V8` | `encrypted_message` gains `recipient_identity_key` (nullable): the recipient's public identity key the sender says the ciphertext was made for, 33 bytes when present (`CHECK` added `NOT VALID`) |
| `V9` | Validates V8's check against existing rows (reads and writes go on during the scan) |
| `V10` | Partial index on `encrypted_message (recipient_sub, recipient_identity_key)` where a key is named, for the backlog's `hasMessagesForEarlierKeys`. Built `CONCURRENTLY`, so it runs outside a transaction and reads and writes go on |
| `V11` | `message_outbox`: messages stored but not yet confirmed by Kafka. One row per message at most (`UNIQUE`). It holds the message id, a trace context and times, and goes once published or with its message (`ON DELETE CASCADE`) |
| `V12` | `device.messages_expired_at` (nullable): when the server last deleted an undelivered message the device could still have opened |
| `V13` | Index on `encrypted_message (created_at)`, for the hourly expiry. Built `CONCURRENTLY`, like V10 |
| `V14` | `device.version`, so that two registrations of one device at the same moment cannot mix; new devices get a `uuidv7()` id, existing ids stay |

**A failed V10 or V13** (a transaction older than the build held it past the 5s `lock_timeout`) leaves a failed row in
`flyway_schema_history`, on which the next `migrate` stops, and can leave an `INVALID` index, which `IF NOT EXISTS`
would skip. End the long transaction (`pg_stat_activity`), then from `db/`, with the index of the migration that failed
(V10: `idx_message_recipient_key`, V13: `idx_message_created_at`):

```bash
docker compose exec postgres psql -U cloak_owner -d cloak -c 'DROP INDEX CONCURRENTLY IF EXISTS idx_message_recipient_key;'
docker compose run --rm flyway repair   # removes the failed history row
docker compose run --rm flyway          # builds the index again
docker compose exec postgres psql -U cloak_owner -d cloak -c 'SELECT indexrelid::regclass FROM pg_index WHERE NOT indisvalid;'
```

The last query should return no rows: `IF NOT EXISTS` would otherwise report success over an invalid index.

**V6 fails on a developer database holding a row outside these bounds** (for example a `device` without a
`registration_id`). No code path writes one, so it should not happen; if it does, remove the row and re-run.

**V4 truncates `encrypted_message`.** The new columns are `NOT NULL` with no default, which cannot be added to a table that already holds rows. Pre-release this is safe and deliberate: the table is a delivery queue of ciphertext, and decrypt-once means a row already delivered can never be decrypted again — there is nothing to backfill and nothing of value to keep. A developer database that predates this branch loses its queued ciphertext, not any readable history (local device history is authoritative).

**One-time prekey consumption:** `GET /v1/keys/{sub}` atomically claims one row from `one_time_prekey` by setting `consumed_at`. Available keys have `consumed_at IS NULL`; consumed ones are retained for auditability.

## Architecture & conventions

See [`CLAUDE.md`](CLAUDE.md) for the schema overview, privacy guardrails (ciphertext-only, minimal metadata), and migration rules.
