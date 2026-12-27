# Server (Spring Boot)

<!-- keel:begin server -->
Java 25 / Spring Boot 4 on **Spring Web MVC + virtual threads**, built as **Hexagonal + DDD under mandatory TDD**.
Root `CLAUDE.md` owns the invariants, workflow, Definition of Done and shared principles; this file adds the server.

## Rules — loaded as skills

The `keel-spring-boot` skills load automatically when working on files in `server/`. Tasks touching `server/` are
dispatched to the `keel-spring-boot:implementer` agent, which preloads them all.

| Need | Skill |
|------|-------|
| Layout, packages, suffixes, ArchUnit, injection, anti-patterns, checklists | `keel-spring-boot:architecture` |
| Aggregates, factories, value objects, `DomainClock` | `keel-spring-boot:domain-model` |
| Use cases, commit helper, handlers, mappers, ports, controllers, HTTP clients, WebSocket | `keel-spring-boot:use-cases-and-adapters` |
| API conventions and the error envelope | `keel-spring-boot:api-and-errors` |
| Flyway, optimistic locking, keyset pagination, atomic claims | `keel-spring-boot:persistence` |
| Retries, circuit breakers, timeouts, idempotency | `keel-spring-boot:resilience` |
| Domain events, outbox, Kafka/Avro | `keel-spring-boot:events-and-messaging` |
| Scheduled jobs, health, shutdown, scaling, rate limits | `keel-spring-boot:jobs-and-operations` |
| Correlation, logs, metrics, OTLP, alerts | `keel-spring-boot:observability` |
| JWKS validation, token trust, input hygiene, config, flags | `keel-spring-boot:security-and-config` |
| TDD on Testcontainers + WireMock, naming, spec tags, Karate | `keel-spring-boot:testing` |
| Virtual threads, CI gates, toolchain gotchas, packaging, release | `keel-spring-boot:tooling-and-release` |

## Non-negotiables

- TDD on real infrastructure: `@SpringBootTest` on Testcontainers + WireMock containers; `@MockBean` never replaces a port.
- Pure domain; constructor injection of configured beans; persist, then publish.
- Timeouts everywhere; declarative `@Retry` + `@CircuitBreaker` per HTTP dependency; idempotent consumers.
- One envelope, `WrappedResponse {data, errors[], traceId}`, including 401/403.
- When the product has login, the acting user is the JWT `sub`; no secrets, PII or content in any signal.
- Tests proving a scenario carry `@Tag("spec:<capability>/<scenario-slug>")`.

## Commands

| Task | Command |
|------|---------|
| Run | `./gradlew bootRun` |
| Unit + ArchUnit | `./gradlew test` |
| Integration | `./gradlew integrationTest` |
| **Full gate — before "done"** | `./gradlew check` |

Java 25 is required; Docker is required once a component adds Testcontainers.
<!-- keel:end server -->

## Project notes

The server is the WebSocket hub, the device-key registry, the message router and the backlog API. It is **untrusted
with message content** (root invariants 1 and 3): it routes, fans out and stores ciphertext only.

**Domain map.** Aggregates: `Message` (ciphertext + routing fields), `Device` and its `DeviceKeyBundle`
(identity key, signed, one-time and Kyber prekeys). Value objects: `ConversationId` (SHA-256 of the two sorted `sub`s),
`MessageCursor` (keyset cursor). Use cases: `RouteMessageUseCase`, `RegisterDeviceKeysUseCase`,
`FetchPreKeyBundleUseCase`, `LookupUserUseCase`, `FetchMessageHistoryUseCase`, `PublishOutboxUseCase`,
`ConfirmSavedMessagesUseCase`, `ExpireMessagesUseCase`. Downstreams: Postgres, Kafka
(`cloak.messages.outbound`), Keycloak (JWKS for tokens; the Admin API for user lookup, with `@Retry` +
`@CircuitBreaker`).

**Privacy guardrails, on top of the stack skills:**
- Ciphertext is an opaque value object; no type has a plaintext field or a `decrypt()`; its `toString()` never prints
  bytes. Mappers and events carry ciphertext and identifiers only, never content; Kafka records carry identifiers
  only, never ciphertext.
- Errors and logs carry codes and ids, never request payloads; a failed message body is never echoed back. User
  lookup and key fetch never put the handle or `sub` in an error body.
- Telemetry: `messageId`, `conversationId`, device ids, `traceId`, status; never body, ciphertext, tokens or PII;
  `sub` never as a metric label.
- No profile may point message routing or AI at a hosted external service; there is no hosted-LLM code path to mock.
- Integration tests assert ciphertext is stored and forwarded byte-for-byte unchanged and that no plaintext appears in
  any log, column or event (`TelemetryPrivacyIntegrationTest`, `MessagePersistenceIntegrationTest`).

**Database:** wired to `db/` as `cloak_app` (DML only, statement/lock/idle timeouts on every connection); Flyway runs
as `cloak_owner` from `db/migration` on the classpath, which the build copies from `../db/migrations`.
`./gradlew bootRun` needs `../dev.sh up` first; the tests need Docker (`IntegrationTestBase` applies `db/initdb` to a
Postgres 18 container).

**Adopted, not scaffolded:** the entry class is `ServerApplication`, there is no `/v1/ping`;
the adoption audit in `docs/specs/product.md` lists the gaps against Keel's skeleton.
