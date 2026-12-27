# Database (Postgres)

<!-- keel:begin postgres -->
Postgres 18 is the system of record, run locally in Docker with a Flyway sidecar that applies `migrations/` on start.
Root `CLAUDE.md` owns invariants, workflow and principles. Server-side persistence patterns (locking, projections,
keyset pagination, upserts, short transactions) live in `keel-spring-boot:persistence`.

## What lives here

| Path | Purpose |
|------|---------|
| `docker-compose.yml` | Postgres (pinned tag), the Flyway sidecar and `migrated`, which `dev.sh up` waits on |
| `initdb/` | First-start SQL: the app role, `pg_stat_statements`, default privileges |
| `migrations/` | **Single source of truth for the schema** |
| `README.md` | How to run the database locally |

The schema overview (tables, owner aggregate, retention) is project-owned: it sits below, outside this block.

## Guardrails

1. Migrations are forward-only and immutable once merged; fix forward. Destructive changes: expand, migrate, contract.
2. Reference identity by `sub`; no emails, names or other PII.
3. Retention per table, the shortest that satisfies the feature.
4. No sensitive data in logs; query logging never captures payloads.
5. No speculative columns or indexes; each is driven by a failing test or a measured query.
6. Owner role runs Flyway; app role has DML only. Timeouts come from `stack.json` (`.keel/project.json` `stacks`).

## Rules: loaded as skills

| Need | Skill |
|------|-------|
| Flyway, locking, non-blocking and expand/contract migrations | `keel-postgres:migrations` |
| Tables, types, keys, indexes, partitions, roles, retention | `keel-postgres:schema-and-data` |

## Commands

| Task | Command |
|------|---------|
| Run with the app | `../dev.sh up` |
| Database only | `docker compose up -d` |
<!-- keel:end postgres -->

## Schema overview

Keep this table current as tables are added.

| Table | Owner aggregate | Retention | Partitioned |
|-------|-----------------|-----------|-------------|
| `device` | Device (owner `sub`, identity key, registration id, device number, time of its last message expiry) | Until the account or device is removed; the expiry time until a new identity key is registered | No |
| `signed_prekey` | Device | Replaced on each bundle publish | No |
| `one_time_prekey` | Device (consumed one per session start) | Replaced on each bundle publish; consumed rows kept | No |
| `kyber_prekey` | Device (PQXDH last-resort Kyber prekey) | Replaced on each bundle publish | No |
| `encrypted_message` | Message (ciphertext + routing fields) | Until its device confirms it, or 30 days (hourly job in the server) | No |
| `message_outbox` | Message (id of a message still to be published, trace context) | Until Kafka has confirmed the record, or with its message | No |

## Project notes

- **Roles** (moved to Keel's shape right after the adoption, ADR 0006): `initdb/01-roles.sql` creates `cloak_owner`
  (owns the schema, runs Flyway), `cloak_app` (what the server connects as: DML only, with statement, lock and
  idle-in-transaction timeouts) and `cloak_monitor` (`pg_monitor` only, for a future Collector). V1–V4 need no change:
  plain DDL, run as the owner.
- **Toolchain:** the Flyway CLI (compose and CI) is 13.13.0 while the server's Boot-managed `flyway-core` is 11.x; both
  write the same history. `pg_stat_statements` is preloaded only in local compose, not in CI or Testcontainers (R3).
- **Ciphertext only.** Message bodies are `bytea` ciphertext. Never add a column, index or generated value derived
  from plaintext. Users are referenced by Keycloak `sub` only; no emails, names or credentials.
- **Cleartext metadata is minimal** (root invariant 3): `encrypted_message` keeps only routing fields (sender and
  recipient `sub` and device ids, conversation id, message type, server receive time, and the recipient's public
  identity key the message was encrypted for). Send time, content type and anything else live inside the encrypted
  payload. A new cleartext column needs a justification in its change.
- **No plaintext in logs:** `log_statement` never captures payloads; query logging stays off for message tables.
- The server's build copies `db/migrations` into its jar (`processResources`, read as `classpath:db/migration`), so
  these files stay the only copy; never duplicate DDL under `server/`.
