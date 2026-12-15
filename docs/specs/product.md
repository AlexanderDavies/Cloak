# Cloak — product design

<!-- Living document, owned by /keel-core:product-design. Edit it in the same PR as the change that alters it. -->

## Summary

Cloak is a privacy-first 1:1 messenger for people who want their conversations unreadable by anyone but the people
in them, including Cloak itself. Messages are encrypted on the sender's device and decrypted only on the
recipient's (Signal PQXDH + Double Ratchet via libsignal); the server, database, queue, identity provider and
telemetry see ciphertext and the minimum routing metadata. AI assistance, when it ships, runs on the device.

## Invariants

The authoritative list is root `CLAUDE.md` §1.

## Architecture

- **Trust boundary:** the device. Everything server-side (server, Postgres, Kafka, Keycloak, telemetry) is untrusted
  with content and sees ciphertext plus routing fields (sender and recipient `sub` and device ids, conversation id,
  message type). Send time and content type travel inside the encrypted payload.
- **Identity:** the app signs in with Keycloak (OIDC authorization code + PKCE, branded theme, self-registration); the
  server validates JWTs locally through JWKS (`aud: cloak-api`). The user key everywhere is the token `sub`.
- **Keys:** on first sign-in the app generates an identity key, a signed prekey, 100 one-time prekeys and a last-resort
  Kyber prekey, stores the private parts in SQLCipher, and publishes the public bundle (`PUT /v1/keys`). A sender
  looks up a user (`GET /v1/users/lookup`) and fetches a bundle (`GET /v1/keys/{sub}`, atomically consuming one
  one-time prekey) to start a session.
- **Messages (synchronous path):** the app sends an envelope over an authenticated WebSocket (`/ws`); the server
  persists it, then publishes it to Kafka (`cloak.messages.outbound`, keyed by recipient `sub`); a consumer delivers it
  to the recipient's open sessions.
- **Backlog (catch-up):** a device fetches messages addressed to it that it missed with `GET /v1/messages`
  (keyset-paginated, rows withheld until they settle), decrypts each once, persists it locally and advances a cursor.
- **Local history:** the app restores threads and the conversation list from SQLCipher without the network; order
  comes from the sender's `sentAt` inside the payload.
- **Observability:** the server exports metrics, traces and logs over OTLP to `obs` (otel-lgtm); every response's
  `traceId` is the OTel trace id; no content, ciphertext or PII in any signal.

## Components

<!-- keel:begin component-map -->
| Component | Stack | Plugin |
|-----------|-------|--------|
| db | Postgres 16 (adopted: one role, no initdb) | keel-postgres |
| server | Spring Boot 4 / Java 25 | keel-spring-boot |
| obs | OpenTelemetry (Grafana LGTM; no Keel Collector yet) | keel-otel |
| queue | Kafka (broker + Schema Registry) | keel-kafka |
| iam | Keycloak (identity) | keel-keycloak |
| app | iOS app | keel-ios |
<!-- keel:end component-map -->

## Capabilities

| Capability | Purpose |
|------------|---------|
| `platform` | The API envelope, error codes, trace correlation and the authenticated identity endpoint |
| `observability` | Telemetry exported over OTLP, correlated end to end, with no content in any signal |
| `device-keys` | Generating, storing and publishing a device's key bundle; fetching another user's bundle |
| `user-lookup` | Finding a user by exact email or username |
| `messaging` | Sending, routing, delivering and decrypting messages between two users |
| `message-history` | The server backlog and the app's local encrypted history |
| `onboarding` | The branded sign-in and registration, key setup and the conversation list a new user lands on |
