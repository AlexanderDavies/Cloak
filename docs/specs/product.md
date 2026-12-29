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
  message type, and the recipient's public identity key a message was made for). Send time and content type travel
  inside the encrypted payload.
- **Identity:** the app signs in with Keycloak (OIDC authorization code + PKCE, branded theme, self-registration); the
  server validates JWTs locally through JWKS (`aud: cloak-api`). The user key everywhere is the token `sub`. The sign-in
  is saved in the device-only Keychain (an offline token, 30 days since its last renewal), renewed by the app as needed
  and restored at launch behind the app lock (Face ID, Touch ID or passcode). One account owns a device's data.
- **Keys:** on first sign-in the app generates an identity key, a signed prekey, 100 one-time prekeys and a last-resort
  Kyber prekey, stores the private parts in SQLCipher, and publishes the public bundle (`PUT /v1/keys`). A sender
  looks up a user (`GET /v1/users/lookup`) and fetches a bundle (`GET /v1/keys/{sub}`, atomically consuming one
  one-time prekey) to start a session.
- **Messages (synchronous path):** the app sends an envelope over an authenticated WebSocket (`/ws`); the server
  stores it together with an outbox row and answers with a receipt. A publisher then sends Kafka a record that names the
  message, without its ciphertext (`cloak.messages.outbound`, keyed by recipient `sub`), and a consumer delivers the
  stored copy to the recipient's open sessions. If Kafka is down, live delivery catches up later; a record that keeps
  failing goes to `cloak.messages.dlq`. Sending the same message again is safe. A frame may be up to
  64 KB. The app shows a message as sent only once the receipt
  says it was accepted.
- **Outgoing queue:** the app saves each message before sending it and sends each contact's messages one at a time, in
  the order written. Without a connection they wait. While connected, a failing message gets up to 5 tries, and after
  those or 24 hours it is marked "Not sent"; the user can send it again unless the server rejected it or it is too long.
- **Connection:** one for all chats while the app is open. It comes back by itself after a loss, and closes in the
  background.
- **Changed keys:** the server refuses a message made for an identity key the recipient has replaced (a reinstall, a new
  iPhone, or signing out and in again). The app fetches the new keys, sends the message again once, and shows a notice
  in the chat.
- **Backlog (catch-up):** a device fetches messages addressed to it that it missed with `GET /v1/messages`
  (keyset-paginated, rows withheld until they settle), decrypts each once, persists it locally and advances
  a cursor. The server deletes a message when its device confirms having saved it (`POST /v1/messages/saved`) or after 30
  days, and the backlog says when a message last expired. The app fetches
  after every connect, skips a message it already has, and confirms each one once it is saved, or, if it cannot be
  opened, once the user has been told. It tells the user once when messages expired.
- **Local history:** the app restores threads and the conversation list from SQLCipher without the network; order
  comes from the sender's `sentAt` inside the payload.
- **Observability:** the server exports metrics, traces and logs over OTLP to `obs` (otel-lgtm); every response's
  `traceId` is the OTel trace id; no content, ciphertext or PII in any signal.

## Components

<!-- keel:begin component-map -->
| Component | Stack | Plugin |
|-----------|-------|--------|
| db | Postgres 18 (owner, app and monitor roles) | keel-postgres |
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
| `messaging` | Sending, routing, delivering and decrypting messages between two users, the server's receipts, and carrying on after a contact's keys change |
| `message-history` | The server backlog and the app's local encrypted history |
| `onboarding` | The branded sign-in and registration, the app's sign-in screen and its failure messages, the key setup screen that registers the device, and the error screens shown when the app cannot start or its keys cannot be loaded |
| `sign-in-session` | Keeping the user signed in: saving, renewing and ending the sign-in, and one account per device |
| `app-lock` | Locking the app with Face ID, Touch ID or the passcode, and covering its content when it is not active |

## Adoption audit (2026-12-15)

Cloak was built before Keel and adopted on 2026-12-15. Each stack's reviewer agent checked its whole folder against
the stack's skills; every finding is below. **Fix now** items are contained and change no behaviour the specs
describe; each is its own `no-behaviour-change` PR. **Roadmap** items are restructures (R) or behaviour changes (H)
with their own design, tracked in `roadmap.md`. The db roles finding (R2) was fixed in its own PR right
after the adoption (ADR 0006).

### Fix now

| # | Component | Finding | Skill |
|---|-----------|---------|-------|
| 1 | iam | `realm-check.py` reports 9 findings: brute-force protection off, refresh tokens not revoked on use, `cloak-server-admin`'s secret is a literal, a `*` redirect URI on `cloak-ios`, three clients with full scope, the test client's direct grants and test users in the realm file. Harden the realm (narrow `cloak-ios` to the exact redirect URI the app sends today, keeping its scheme, for login and post-logout redirects alike; H4 changes the scheme), move the test client and users to a test-only import, then run the check in CI and have the `iam` job prove Keycloak loads the realm. Done: `RealmHardeningIntegrationTest` proves lockout, single-use refresh tokens and the exact redirect; `cloak-ios`'s `webOrigins` is gone too (a native app sends no origin). | `keel-keycloak:realm` |
| 2 | iam | The admin console listens on every interface with `admin` / `admin`; the image is the floating `26.0` tag with no healthcheck. Bind `127.0.0.1:8081`, move the admin credentials to `.env` (with `.env.example`), pin the patch version, add a healthcheck. Done: 26.0.8 for compose and the integration tests (CI checks the ports). | `keel-keycloak:realm` |
| 3 | iam | No login or admin events: turn on events with an expiry, admin events with details off. Done: both kept 7 days; `RealmEventsIntegrationTest` proves a login and an admin action are recorded, the admin event without its request body. | `keel-keycloak:realm` |
| 4 | obs | Ports 4317, 4318 and 3000 are published on every interface, and Grafana gives anonymous users Admin. Bind them to `127.0.0.1`. Done (CI checks it). | `keel-otel:telemetry` |
| 5 | queue | Kafka (9092) and the Schema Registry (8085) are published on every interface. Bind them to `127.0.0.1`. Done (CI checks it). | `keel-kafka:producers-and-consumers` |
| 6 | server | The Kafka producer has no `delivery.timeout.ms` / `request.timeout.ms`; bound them. Done: 30 s delivery, 10 s request and 10 s `max.block.ms` (5 s since H9) (`send()` itself blocked up to 60 s for metadata), with `acks=all` and idempotence stated rather than left to client defaults; `KafkaProducerSettingsIntegrationTest` checks the publisher's template. Found on the way: a failed send logged the record's key (the recipient `sub`) and the envelope (sender and recipient), and so did Spring Kafka's DEBUG line; the failure is now logged by topic and cause, and the DEBUG line by topic only (`SendLogPrivacyIntegrationTest`). | `keel-kafka:producers-and-consumers` |
| 7 | server | No OTLP export timeout and no test that the server keeps serving with the telemetry backend unreachable. Done: Boot's defaults gave each span and log export 10 s but 10 s to connect, and the span processor waited 30 s; now 10 s per export, 2 s to connect and a 10 s span-processor wait, with the span queue (2048) stated, read back from the SDK's objects (`OtlpExportBoundsIntegrationTest`). Metrics go through Micrometer's OTLP sender, fixed at 1 s / 10 s (Boot's `connect-timeout` / `read-timeout` don't reach it). `TelemetryFailsOpenIntegrationTest` starts the server with the endpoint hung, and requests still succeed within a second. | `keel-otel:telemetry` |
| 8 | server | No tests that an expired, wrongly signed or wrong-audience token is refused. Done: `TokenRejectionIntegrationTest` (a token for another audience, one with no `aud`, one fetched through `127.0.0.1` so only `iss` is wrong, an altered signature, `alg: none`, HS256 keyed with the realm's public key) and `ExpiredTokenIntegrationTest` (a 10 s token, the skew set to 0 through the new `cloak.auth.clock-skew`, 60 s and at most 60 s) each get 401. Found on the way: those 401s (all but the audience one) came from Spring's own entry point, with no envelope and a `WWW-Authenticate` naming the failed check; and a token with no `aud` threw in the audience check (a 500 turned 401 by the error page, with an ERROR log). Refused tokens now answer through the server's entry point (the access-denied handler is stated on the resource server too; 403s are unchanged), the envelope and `error_description="Invalid token"`, and the audience check is a `JwtClaimValidator`. A 401 with no token now also carries `WWW-Authenticate: Bearer resource_metadata=…` (RFC 6750), where it had none; the page it names, `/.well-known/oauth-protected-resource`, now names the realm and no longer claims certificate-bound tokens. | `keel-keycloak:tokens-and-clients` |
| 9 | server | No `Dockerfile`; add Keel's layered, non-root image, with migrations on the classpath (`processResources`) instead of `filesystem:../db/migrations`. Done: `processResources` copies `../db/migrations` to `db/migration` in the jar and Flyway reads `classpath:db/migration` (`PostgresWiringIntegrationTest` checks the location and that every file was applied); the plain jar is off. The two-stage `Dockerfile` extracts Boot's layers and runs them as uid 1001 on a JRE pinned by version and digest; the image migrated a fresh Postgres 18 and started. CI builds the image and checks its user. Keel's own skeleton was single-stage and unpinned, and its CI job built no image (adoption issue 24). | `keel-spring-boot:tooling-and-release` |
| 10 | db | No length `CHECK` on unbounded `text` columns (`device.owner_sub`, `device.algorithm`, `encrypted_message.sender_sub`, `recipient_sub`, `conversation_id`); no closed-set `CHECK` on `message_type`; no range `CHECK` on `device_number` and `registration_id`; `device.registration_id` is nullable, and `PreKeyBundleQueryAdapter` would serve a NULL as 0, outside the contract's 1..16383. A fix-forward migration (`NOT VALID`, then `VALIDATE`; for `registration_id`, `CHECK (registration_id IS NOT NULL) NOT VALID`, `VALIDATE`, then `SET NOT NULL`). Done (small-change lane, on the user's call): V5 adds the checks `NOT VALID` (subs ≤ 255, `algorithm` `CURVE25519`, `registration_id` 1..16383 and not null, `device_number` ≥ 1, `conversation_id` 64 lowercase hex, `message_type` 2 or 3), V6 validates them, V7 sets `registration_id` `NOT NULL`. `SchemaConstraintsIntegrationTest` writes each bad row as `cloak_app`. The one behaviour change: the server never bounded `toSub`, so a frame with one over 255 characters (or none: that used to fail with a `NullPointerException` that closed the session) is now dropped like any invalid frame (messaging spec, envelope contract 1.1) instead of stored. `sender_device_id` and `recipient_device_id` stay unbounded: nothing validates them yet. | `keel-postgres:schema-and-data` |
| 11 | app | Errors swallowed with `try?` (`ChatThreadViewModel`, `GRDBBacklogCursor`, `GRDBRegistrationState`, `CloakApp`); `PreKeyBundleClient` ignores the envelope's `traceId` and `errors`. Surface or log them by code. Done: every client decodes one shared `WrappedResponse`; a failure throws `HTTPStatusError` with the status, the envelope's codes and `traceId` (the HTTP runners used to drop the error body), and the client logs it by operation name, codes and `traceId`. The `try?` sites that hid store failures (the four named, plus `RootView`, `SessionEstablisher.hasSession` and `GRDBDeviceKeyVault.hasIdentity`) keep their fallback and log the failure by SQLite code (`StoreFailureLoggingTests` reads the log). Found on the way: a failed read of the registration flag makes the next launch generate and publish a new identity, and the README's "retries without regenerating keys" is wrong (follow-up); the chat screen shows `localizedDescription` (§14.2). | `keel-ios:api-and-errors` |
| 12 | app | Server and Keycloak URLs are hard-coded; move them to `.xcconfig` per configuration. Done: `Config/Debug-Local`, `Staging` and `Release.xcconfig` hold `API_BASE_URL`, `OIDC_ISSUER` and `OIDC_CLIENT_ID`, read through `Info.plist` into `AppConfig` (`AppConfigTests` reads the test host's bundle); the scheme runs and tests `Debug-Local`, and the `Podfile` maps the configurations. The localhost ATS exception is now `Debug-Local` only. Staging and Release are empty (no such environments yet), so they stop at the "Cloak isn't set up" launch error screen; Keel's skeleton shipped `api.example.com` placeholders there, which a forgotten edit would have sent signed-in requests to (adoption issue 26). | `keel-ios:tooling-and-release` |
| 13 | app | No `PrivacyInfo.xcprivacy` in the app target. Done: `Cloak/PrivacyInfo.xcprivacy` declares no tracking, no required-reason APIs, and three collected data types, linked and for app functionality only: the user id (`sub`), and the email address and name that Keycloak's sign-up page asks for. `PrivacyManifestTests` reads it from the built app. The App Store labels should match when they are written. | `keel-ios:tooling-and-release` |

### Roadmap

| Row | Component | Finding | Skill |
|-----|-----------|---------|-------|
| R1 | app | One XcodeGen target with `Feature/` and `Foundation/` folders, not the layered SwiftPM package graph with `check-layers` (ADR 0005); libsignal stays behind one Foundation package (ADR 0004). The composition root is `AppGraph`, in the app target; no String Catalog or accessibility pass; no UI or snapshot tests; app fakes do not read `docs/contracts/fixtures/`; no dedicated test simulator; `os.Logger` not used consistently. Keel's block in `app/CLAUDE.md` describes this target shape. | `keel-ios:architecture`, `keel-ios:accessibility-and-localization`, `keel-ios:testing`, `keel-ios:observability`, `keel-ios:tooling-and-release` |
| R2 | db | One `cloak` role (a superuser, from `POSTGRES_USER`) owns the schema, runs Flyway and serves the server, with no statement, lock or idle-in-transaction timeouts and no `lock_timeout` for Flyway; Keel separates owner (Flyway), app (DML only) and monitor roles in `initdb/` and runs Postgres 18 (Cloak: 16). Done right after the adoption (ADR 0006). | `keel-postgres:schema-and-data`, `keel-postgres:migrations` |
| R3 | obs | `otel-lgtm` alone: no Keel Collector, no receivers for Postgres (`cloak_monitor` is ready), Kafka and Keycloak (whose user-event metrics need Keycloak newer than the pinned 26.0.8, then `KC_METRICS_ENABLED` and `KC_EVENT_METRICS_USER_ENABLED` in `iam/docker-compose.yml`; 26.8.2 needs nothing more), no SLOs, burn-rate alerts or runbooks. Dashboards live in `obs/dashboards/` with `allowUiUpdates: true`. The server reports `service.name` `cloak-server` (not `server`) with no `service.namespace` or `deployment.environment.name`, reads only `OTLP_HTTP_URL` (not `OTEL_EXPORTER_OTLP_ENDPOINT`), and emits Micrometer's `http.server.requests` in ms, not `http.server.request.duration` in seconds, which burn-rate rules need. | `keel-otel:telemetry`, `keel-otel:dashboards-and-alerts` |
| R4 | queue | Topics from `create-topics.sh` and Avro schemas in `server/src/main/avro/`; Keel keeps topics as code (`topics.sh`) and schemas in `queue/schemas/` with a `history-check` in CI. Retention is set in `create-topics.sh` and `KafkaTopicsConfig` (since Feature 4, part 1); the compatibility level is the registry default (BACKWARD, not `BACKWARD_TRANSITIVE`); the DLQ is one shared `cloak.messages.dlq`, not `<topic>.dlq`; `outbound` is not a past-tense event name. The producer may register schemas (`auto.register.schemas` and `use.latest.version` unset) and `KafkaTopicsConfig` creates the outbound and dead-letter topics from code; both go once `topics-lib.sh` registers schemas and creates topics, or a fresh stack could not send. | `keel-kafka:topics-and-schemas` |
| R5 | iam | No runbooks; production settings (external database, HTTPS, secrets) not described; no `cloak-api` client scope, roles or default roles. | `keel-keycloak:realm` |
| R6 | server | Entry class `ServerApplication` rather than Keel's `<Name>Application`. | `keel-spring-boot:architecture` |
| H1 | server, queue | `KafkaMessagePublisherAdapter` sends without awaiting the result and there is no outbox, so a broker failure or a crash after commit loses the live delivery (the message still arrives with the next backlog fetch). Consumers are not idempotent on message id; no `ErrorHandlingDeserializer` or dead-letter recoverer, so failed records are logged and skipped; no test of a dead-letter path or a redelivered duplicate. Done in Feature 4, part 1 (`2026-12-26-reliable-delivery`): a message and its outbox row are stored in one transaction, sends are awaited and tried again, and the Kafka record names the message instead of carrying it. A second record delivers only what is still stored; the app skips an id it already has (part 2, `2026-12-29-offline-delivery-app`). Undecodable records and those that fail three times go to `cloak.messages.dlq`; an outage of the database or the Schema Registry is waited out. A repeated message no longer overwrites the stored one. `OutboxIntegrationTest`, `DeliveryFailureIntegrationTest`, `RepeatedMessageIntegrationTest`. | `keel-kafka:producers-and-consumers`, `keel-spring-boot:events-and-messaging` |
| H2 | server | With no keys cached and Keycloak unreachable, every authenticated request gets 401 (which tells clients to sign in again) and an ERROR stack trace in the log, not 503 with `Retry-After`. Keys are cached about 5 minutes (Nimbus default) with no outage tolerance, and an unknown `kid` is refetched at once with no rate limit. (Startup no longer needs Keycloak: the issuer and the key URL are configured apart, so there is no discovery call; `KeycloakDownStartupIntegrationTest`.) | `keel-keycloak:tokens-and-clients` |
| H3 | db, server | `device.id` is a random v4 UUID (rule: `bigint` identity or `uuidv7()`); the `device` aggregate has no `version` column or `@Version`; `encrypted_message` has no retention (decide with Feature 4). Done in Feature 4, part 1 (`2026-12-26-reliable-delivery`): new devices get a `uuidv7()` id (existing ids stay); `device.version` with `@Version`, and the loser of two registrations at the same moment gets 409; a message is deleted once its device confirms it, or after 30 days. `ConcurrentRegistrationIntegrationTest`, `SavedMessagesIntegrationTest`, `MessageExpiryIntegrationTest`. | `keel-postgres:schema-and-data` |
| H4 | iam, app | The iOS redirect URI `com.cloak.app://oauth-callback` (exact since fix now 1) differs from Keel's `com.cloak.app:/oauth2redirect`: a contract change for both sides. | `keel-keycloak:realm` |
| H5 | app | No `X-App-Version` header or 426 handling for a minimum supported version: that part is now H10. Sign-out is done: Sign Out, in the conversation list's settings menu, deletes everything Cloak holds on the iPhone and ends that iPhone's sign-in only (`changes/archive/2026-12-26-sign-out`). | `keel-ios:auth-and-security`, `keel-ios:api-and-errors`, `keel-ios:tooling-and-release` |
| H6 | iam, app | No password policy, `verifyEmail`, or OTP / WebAuthn required actions. Turning them on changes self-registration (onboarding spec), and `verifyEmail` needs SMTP or a local mail catcher. | `keel-keycloak:realm` |

**Carried into the first PR that touches each file** (reviewers' minor notes on files that are closed after review):
all three are done: `obs/CLAUDE.md` in fix now 4, `queue/CLAUDE.md` in fix now 5, `iam/CLAUDE.md` in fix now 2.
