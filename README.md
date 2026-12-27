# Cloak

A privacy-first, end-to-end encrypted messaging app. Messages are encrypted on-device and the server never holds
plaintext. AI features run locally via an on-device model (Gemma 3N), so no user data is sent to a hosted LLM.

This project uses [Keel](https://github.com/AlexanderDavies/keel) on top of Superpowers. Open it in Claude Code and
trust the folder; Keel loads automatically from `.claude/settings.json`. Run `/keel-core:help` to see where the
project is and what to do next.

## Components

| Folder | Description |
|--------|-------------|
| `app/` | iOS client (Swift / SwiftUI) |
| `server/` | Backend API and WebSocket hub (Java 25, Spring Boot 4) |
| `iam/` | Keycloak realm configuration — identity & access management |
| `db/` | PostgreSQL schema and migrations (Flyway) |
| `queue/` | Kafka (broker + Schema Registry) and topic configuration |
| `obs/` | Local observability stack (`grafana/otel-lgtm`: Collector + Prometheus + Loki + Tempo + Grafana) |

## Architecture

- **Transport:** WebSockets, with automatic fallback to long-polling
- **Encryption:** End-to-end — encrypt/decrypt on device only (Signal X3DH/PQXDH + Double Ratchet via libsignal). For a from-first-principles walkthrough of the whole scheme, see **[`docs/ENCRYPTION.md`](docs/ENCRYPTION.md)**.
- **Identity:** Keycloak — user accounts and authentication via OpenID Connect (OAuth 2.0); the server validates JWTs and never handles passwords
- **Storage:** PostgreSQL — public key registry, and encrypted messages until their device has saved them, at most 30 days
- **Delivery:** Kafka — tells the server which stored messages to deliver live; recipients who were offline fetch theirs from PostgreSQL through the server
- **Observability:** App-level metrics, traces, and logs exported over OTLP to an OpenTelemetry Collector seam (locally `grafana/otel-lgtm`); never any ciphertext or PII in a signal
- **AI:** On-device inference (Gemma 3N or similar) — no message content leaves the device

## Running locally

You'll need PostgreSQL, Kafka, and Keycloak running before starting the server. Each lives in its own folder with its own `docker-compose.yml`; the root `dev.sh` script brings them all up together (and creates the Kafka topics). Then start the server in its own terminal.

```bash
# Start all infra (Postgres, Kafka, Keycloak, observability) and create Kafka topics
./dev.sh up

# Server
cd server && ./gradlew bootRun
```

Use `./dev.sh down` to stop everything, or run `docker compose up -d` inside an individual folder (`db/`, `queue/`, `iam/`, `obs/`) to iterate on one component in isolation. Telemetry is viewable in Grafana at `http://localhost:3000` once the server is running (see `server/README.md` → Observability).

The iOS app is run via Xcode — open `app/` once the project is initialised.

## Docs

| Path | What |
|------|------|
| `docs/specs/product.md` | Product design: summary, architecture, components, capabilities, adoption audit |
| `docs/specs/roadmap.md` | The slices, shipped and planned |
| `docs/specs/capabilities/` | Current behaviour, one spec per capability |
| `docs/specs/changes/` | Change specs; `archive/` holds every shipped slice |
| `docs/plans/` | Implementation plans |
| `docs/contracts/` | Client ↔ server contracts and fixtures |
| `docs/adr/` | Decisions that span slices |
| `docs/ENCRYPTION.md` | The cryptographic scheme from first principles |
| `.keel/memory/` | Session memory: current state and daily logs |

## Prerequisites

- Java 25+
- Docker (for PostgreSQL and Kafka in local development)
- Xcode 16+ with an iOS 17+ simulator or device
