# 0006 — Postgres 18 with owner, app and monitor roles

- **Status:** accepted
- **Date:** 2026-12-16
- **Related spec(s):** none (infrastructure; no behaviour a capability spec describes changes)

## Context
Until the Keel adoption, Cloak ran Postgres 16 with one role: the server connected as the database owner, ran Flyway
with the same credentials and set no statement, lock or idle-in-transaction timeouts. A bug or an injected query in
the server could therefore drop tables or rewrite the migration history, and a stuck transaction could hold locks
indefinitely. Keel's `keel-postgres` stack separates these duties into three roles and pins Postgres 18.

## Options considered
1. Keep one role on 16 and record the gap as a roadmap restructure: the adoption PR stays docs-only, but the
   least-privilege gap stays open on every later change.
2. Move to Postgres 18 with Keel's three roles during the adoption: the adoption PR changes how the server connects,
   the local volume and CI, but every later change starts least-privilege.

## Decision
Option 2, on the user's call. `db/initdb/01-roles.sql` creates `cloak_owner` (owns the schema, runs Flyway),
`cloak_app` (DML only, no access to `flyway_schema_history`) and `cloak_monitor` (`pg_monitor`, for the Collector).
The server connects as `cloak_app` with `statement_timeout=5s`, `lock_timeout=2s` and
`idle_in_transaction_session_timeout=10s`; Flyway runs as `cloak_owner` with `lock_timeout = '5s'`.
`PostgresWiringIntegrationTest` proves the split on the same `initdb` the local stack and CI use.

## Consequences
- The PG 16 volume `cloak-db_cloak-pgdata` cannot be opened by 18; local data is recreated (`db/README.md`).
- A migration that needs more than DML runs only through Flyway as the owner.
- `cloak_monitor` waits for the Collector (roadmap R3).
- Production role passwords come from the secret store; the `local-only-*` values are for local and test only.
