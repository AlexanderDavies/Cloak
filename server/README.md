# Cloak — Server

Spring Boot 4 backend. Authenticates requests by validating Keycloak-issued OIDC/OAuth 2.0 JWTs (it delegates login and credential management to Keycloak), manages WebSocket connections for real-time messaging, and routes encrypted message payloads between clients. Stores each encrypted message in PostgreSQL until its device has saved it, and publishes a record naming it to Kafka for live delivery. The server never decrypts message content.

## Prerequisites

- Java 25+
- PostgreSQL on `localhost:5432`, Kafka on `localhost:9092`, Schema Registry on `localhost:8085`, and Keycloak on `localhost:8081` — start them all (and create the Kafka topics) with `./dev.sh up` from the repo root
- Keycloak supplies the OIDC issuer the server validates tokens against
- **Slice 2 — user lookup:** a `cloak-server-admin` confidential service-account client in Keycloak with the `view-users` role is required for `GET /v1/users/lookup`. See `../iam/README.md` for setup and `application.yml` for the `cloak.keycloak-admin.*` bindings.

## Run locally

```bash
./gradlew bootRun
```

Server starts on `http://localhost:8080` by default.

## Test

```bash
./gradlew test              # fast unit + ArchUnit boundary tests
./gradlew integrationTest   # @SpringBootTest on Testcontainers (Docker required)
./gradlew check             # everything + Checkstyle (Google) + JaCoCo ≥90% gate
```

Integration tests start real Postgres, Kafka, and Keycloak containers and apply
the Flyway migrations, which the build copies from `../db/migrations` onto the classpath
(`processResources`, `PostgresWiringIntegrationTest`). Quality gates (Checkstyle, JaCoCo
≥90%) fail the build on violation — see root `CLAUDE.md`.

## Package

```bash
./gradlew clean bootJar && docker build -t cloak-server:$(git rev-parse --short=12 HEAD) .
```

The jar carries the migrations, so `java -jar` and the image migrate as `bootRun` does. The `Dockerfile`
(keel-spring-boot:tooling-and-release §20.1) has two stages: the first splits the boot jar into Boot's layers, and
the second runs them as uid 1001 on `eclipse-temurin` 25 JRE, pinned by version and digest (bump both together).
`.dockerignore` lets in only the jar. Point it at the platform with `SPRING_DATASOURCE_URL`,
`SPRING_DATASOURCE_PASSWORD`, `SPRING_FLYWAY_PASSWORD` and the other relaxed-binding variables. CI builds the
image after `check` and fails if it runs as root.

**Rolling back** to a version from before the outbox: that version cannot read the records this one publishes, which no
longer carry the message itself. Stop the server first. Then either wait until Kafka has deleted the records of
`cloak.messages.outbound` (about an hour), or skip them:

```bash
docker exec cloak-kafka /opt/kafka/bin/kafka-consumer-groups.sh --bootstrap-server localhost:9092 \
  --group cloak-server --topic cloak.messages.outbound --reset-offsets --to-latest --execute
```

It worked only if it lists a new offset for each partition. If it says that the group is not inactive, wait a minute and
run it again; it exits 0 either way.

Only live delivery is skipped: the messages stay in the database, and the backlog brings them.

## Configuration

Edit `src/main/resources/application.yml` for local overrides (port, database URL, Kafka broker address, etc.).

The Kafka producer sends with `acks=all` and idempotence on; `send()` waits at most 5 s for metadata or buffer space
(Kafka's default is 60 s; it runs on the outbox publisher's thread, never on one that reads a connection's frames), and
a record handed to the producer is given up on after 30 s, each request 10 s (default 2 minutes). `KafkaProducerSettingsIntegrationTest` checks the template the publisher uses. A failed send is logged by
topic and cause only, and Spring Kafka's DEBUG lines name a record by its topic, never its key or envelope
(`SendLogPrivacyIntegrationTest`). Never turn on TRACE for `org.springframework.kafka.core` outside your own machine:
its producer factory prints whole records there.

A database call ends after 5 s and a wait for a lock after 2 s, by the server's own timeouts in Postgres. When the
database hangs or the network to it is gone, those never run out, so the driver gives up on an answer after 7 s and closes
the connection (`socketTimeout`, `DatabaseOutageIntegrationTest`). Flyway's connections have no such limit. A call waits
at most 3 s for a free connection (`connection-timeout`), up to 5 s longer if the database hangs. Keep these under the 10 s
after which the app gives up on a receipt: it has to hear before then that its message cannot be stored for now. Each limit
holds for one wait, not for a whole frame: several in a row can pass the 10 s, which costs the message one of its tries.

Settings for stored messages and their delivery:

| Setting | Default | Meaning |
|---------|---------|---------|
| `cloak.outbox.poll-delay` | `1s` | How often the publisher looks for messages still to be published |
| `cloak.delivery.outage-retry-delay` | `5s` | How often a published record is tried again while the database or the Schema Registry is down |
| `cloak.messages.backlog-settle-lag` | `3s` | `GET /v1/messages` withholds younger messages |
| `cloak.messages.retention` | `30d` | Age at which an unconfirmed message is deleted. Write the unit: a bare number is milliseconds. Under 1 day the server does not start |
| `cloak.messages.expiry-delay` | `1h` | Time between expiry runs |
| `cloak.messages.expiry-initial-delay` | `1m` | Time from the start to the first run |
| `cloak.messages.expiry-batch-size` | `500` | Messages deleted per transaction, at least 1 |

The server creates `cloak.messages.outbound` and `cloak.messages.dlq` at start and sets their retention, also on topics
that exist (`KafkaTopicsConfig`, kept in step with `../queue/create-topics.sh`).

## Observability

The server exports **metrics, traces, and logs over OTLP** to a local `grafana/otel-lgtm` stack
(Collector + Prometheus + Loki + Tempo + Grafana), started by `./dev.sh up` as the `obs/` component.

- **View it:** Grafana at `http://localhost:3000` (anonymous admin, local dev only). The provisioned **"Cloak server —
  overview"** dashboard shows HTTP rate/latency/errors, routed and refused message rates, Kafka consumer lag, Hikari
  pool, and JVM stats.
- **Routing:** the `cloak.message.route` timer and span include writing the sender's receipt. A refusal (the
  recipient's keys had changed) is logged at info with its message id and counted in `cloak_messages_refused_total`.
- **Delivery health:** none of these has a label for a user or message, and none is on the dashboard yet.

  | Metric | Meaning |
  |--------|---------|
  | `cloak.outbox.oldest.age` | Age in seconds of the oldest message still to be published; 0 when there is none. It grows while publishing is stuck. `NaN` while unknown: before the first look at the database and from a failed look to the next good one. A comparison with `NaN` is never true, so an alert on `x > N` misses it: use `x unless x <= N`, which catches both. `max_over_time` skips `NaN` |
  | `cloak.outbox.failures` | Failed attempts to publish |
  | `cloak.messages.dead_lettered` | Records moved to `cloak.messages.dlq` |
  | `cloak.messages.confirmed` | Messages deleted because their device saved them |
  | `cloak.messages.expired` | Messages deleted because no device saved them in time |
- **Follow one request:** every response carries an `X-Trace-Id` header (and `traceId` in the body)
  that **is the OTel trace id** — paste it into Grafana → Explore → Tempo to see the full
  WS/HTTP → JDBC → Kafka trace, and the correlated Loki logs (filter `| trace_id="<id>"`).
- **Not traced:** the outbox's own housekeeping (its poll, claims and age query), which would add two traces a second
  to an idle server. A database call is traced, and timed as `jdbc.*`, only within something that is itself observed
  (`ObservabilityConfig`, `IdleOutboxTracingIntegrationTest`).
- **Privacy:** no ciphertext, message body, key or PII is ever exported; `sub` is never a metric label, nor in a
  message's trace or logs (asserted by `TelemetryPrivacyIntegrationTest`, on that message's own trace). A path can hold a
  `sub`, so a failed request is logged with its method and route (`GET /v1/keys/{sub}`), or as "no route" when none took
  it, and its span has the route but not the raw path (`http.url`).
- **Fail-open:** the OTLP exporters are non-blocking — if the stack is down the server keeps serving.
  Spans and logs are batched off the request path (span queue 2048, dropped when full); every span
  and log export gives up after 10 s (2 s to connect) and the span processor waits 10 s at most, set
  in `application.yml` and read back by `OtlpExportBoundsIntegrationTest`. Metrics use Micrometer's
  OTLP sender, fixed at 1 s to connect and 10 s to read (not configurable).
  `TelemetryFailsOpenIntegrationTest` starts the server with every exporter pointed at an endpoint
  that accepts connections and never answers; requests still succeed within a second.

Endpoints are overridable per environment via `OTLP_HTTP_URL`; in production the same OTLP target is a
standalone OpenTelemetry Collector (no app change). See `keel-spring-boot:observability` and `obs/README.md`.

## API

### Response envelope

Every REST response — success or failure — is a `WrappedResponse`:
`{ "data": …, "errors": …, "traceId": … }` (keel-spring-boot:api-and-errors). On success `data`
carries the resource and `errors` is `null`; on failure `data` is `null` and `errors` is a
non-empty array of `{ code, message, field? }`, one element per distinct problem (bean
validation yields one per field). `traceId` is on every body and also returned as the
`X-Trace-Id` response header (set by `CorrelationFilter`, which echoes an inbound `X-Trace-Id`
or generates one). Error `message`s are sanitised, stable text — never stack traces, SQL,
ciphertext, or PII. While the database cannot be reached or cannot answer for now (`DeliveryOutages`), every endpoint that
needs it answers 503 with the code `DEPENDENCY_UNAVAILABLE`, after 3 s when no connection can be had; the same request may
be sent again. The advice logs one warning for each such request, with the route (`/v1/keys/{sub}`, never the `sub`), the
exception's class and the SQLState if there is one: 08001 is a database that cannot be reached, 57014 a slow statement,
55P03 a lock. Any other fault is a 500 `INTERNAL_ERROR`, logged with its stack trace
(`DatabaseOutageIntegrationTest`). Auth failures (401/403) emit the same envelope from the Spring Security
entry point / access-denied handler. A 401 also carries `WWW-Authenticate` (RFC 6750), set by
Spring's bearer entry point. With no token it is `Bearer resource_metadata="…"`, the URL of the open
`/.well-known/oauth-protected-resource` (RFC 9728: the realm as authorization server, plain bearer
tokens); with a refused one,
`Bearer error="invalid_token", error_description="Invalid token", error_uri=…, resource_metadata=…`,
never which check failed.

### `GET /v1/me`

Returns the authenticated caller's Keycloak `sub`.

```
Authorization: Bearer <Keycloak access token>
→ 200 { "data": { "sub": "<sub>" }, "errors": null, "traceId": "<id>" }
→ 401 { "data": null, "errors": [ { "code": "UNAUTHORIZED", "message": "Authentication required" } ], "traceId": "<id>" }
     when the token is missing, expired, wrongly signed, or has the wrong issuer or audience
```

### `PUT /v1/keys`

Publishes (or replaces) the calling device's public Signal Protocol prekey bundle. The server
records public key material only — private keys never leave the device. Idempotent: a second PUT
replaces the existing bundle for the same `(owner, deviceId)` pair.

```
Authorization: Bearer <Keycloak access token>
Content-Type: application/json

{
  "registrationId": 12345,
  "deviceId": 1,
  "identityKey": "<base64, 33 bytes>",
  "signedPreKey": { "keyId": 1, "publicKey": "<base64, 33 bytes>", "signature": "<base64, 64 bytes>" },
  "oneTimePreKeys": [ { "keyId": 1, "publicKey": "<base64, 33 bytes>" } ]
}

→ 204 No Content     on success
→ 400 Bad Request    when key bytes have wrong length, duplicate one-time prekey ids, or missing fields
→ 401 Unauthorized   when the token is missing, expired, or fails audience validation
→ 409 Conflict       (code CONFLICT) when another bundle for the device was published at the same moment
```

Two bundles published at the same moment never mix: one is stored whole, the other gets the 409 and may be sent again
(`ConcurrentRegistrationIntegrationTest`).

The owner `sub` is taken from the validated JWT — the body never carries the caller's identity.

### `GET /v1/keys/{sub}`

Fetches a recipient's public prekey bundle for X3DH key agreement (Slice 2). Atomically
consumes exactly one one-time prekey from the recipient's pool (sets `consumed_at`; if no
OTP is available the bundle is returned without one). Flyway **V3** adds the `kyber_prekey`
table for ML-KEM-1024 (PQXDH) material; `PUT /v1/keys` stores a last-resort Kyber key
alongside the EC keys.

```
Authorization: Bearer <Keycloak access token>
→ 200 { "data": { "registrationId": …, "deviceId": 1, "identityKey": "<b64>",
                  "signedPreKey": { "keyId": …, "publicKey": "<b64>", "signature": "<b64>" },
                  "oneTimePreKey": { "keyId": …, "publicKey": "<b64>" } | null,
                  "kyberPreKey": { "keyId": …, "publicKey": "<b64>", "signature": "<b64>" } },
        "errors": null, "traceId": "<id>" }
→ 404 Not Found    when no device is registered for {sub}
→ 401 Unauthorized when the token is missing, expired, or fails audience validation
→ 503 Service Unavailable (code DEPENDENCY_UNAVAILABLE) while the database cannot answer. No one-time prekey was
      consumed, unless the connection was lost while the fetch was being committed: then one may be used up unseen
```

### `GET /v1/users/lookup?handle=`

Resolves an exact email address or username to the recipient's Keycloak `sub` and device
number. Exact-match only — no prefix search, no listing (privacy: root CLAUDE.md §0.6).
Uses the `cloak-server-admin` service account to call the Keycloak Admin REST API.

```
Authorization: Bearer <Keycloak access token>
→ 200 { "data": { "sub": "<uuid>", "deviceId": 1 }, "errors": null, "traceId": "<id>" }
→ 404 Not Found          when no exact match exists
→ 401 Unauthorized       when the token is missing, expired, or fails audience validation
→ 503 Service Unavailable (code DEPENDENCY_UNAVAILABLE) when the Keycloak Admin API is unreachable —
      retries on 5xx / timeouts / 429 are exhausted, or the circuit breaker is open
→ 502 Bad Gateway        (code UPSTREAM_REJECTED) when the Keycloak Admin API returns a definitive 4xx
      (e.g. the service-account credentials are misconfigured)
```

Outbound calls to the Keycloak Admin API carry idempotent retries and a circuit breaker
(Resilience4j `@Retry`/`@CircuitBreaker`, tuned under `resilience4j.*` in `application.yml`,
keel-spring-boot:resilience). Transient failures (5xx, connect/read timeouts, 429) are retried and, if
they persist or the breaker opens, surface as **503**; a definitive 4xx surfaces as **502**. The
upstream response body is never logged or returned (privacy: root CLAUDE.md §0.6).

### `/ws` — WebSocket

Requires `Authorization: Bearer <Keycloak access token>` at the HTTP upgrade handshake.
Unauthenticated upgrade attempts are rejected with HTTP 401.

**Inbound frame (client → server):** matches `docs/contracts/slice3-message-envelope.md`. The
client sends `{ messageId, toSub, toDeviceId, fromDeviceId, messageType, conversationId,
ciphertext(base64), toIdentityKey(base64, optional) }` — there is no `fromSub` in the inbound frame; the server derives the sender
identity from the authenticated JWT `sub`. `conversationId` is a deterministic canonical id
(`sha256_hex` of the sorted, `:`-joined member subs); the server **recomputes and validates** it
against the authenticated sender and `toSub`, and **drops the frame** (no persistence, no publish)
on mismatch. `messageType` is `2` (`SignalMessage`) or `3` (`PreKeySignalMessage`) — any other
value is rejected the same way, since the recipient cannot decode it and a single undecodable row
would break its whole backlog page. A missing `toSub`, or one over 255 characters, is dropped too (contract 1.1);
the database refuses one as well (`V5`), but the use case drops it first so the sender's session
stays open (`RoundTripIntegrationTest`, `SchemaConstraintsIntegrationTest`).

`toIdentityKey` is the recipient's public identity key the ciphertext was made for. When it is not the recipient
device's current key, or the recipient has no device, the message is neither stored nor published, and it counts in
`cloak.messages.refused`. The device row is locked from the check to the commit, so a new registration waits and a
message is never checked against one key and stored after its replacement. A value that is not base64 of 33 bytes
drops the frame. A frame without the field is accepted unchecked (`OutdatedRecipientKeysIntegrationTest`).

A frame may be up to 64 KB (65,536 characters; frames are ASCII, so bytes too). A larger one closes the connection with
code 1009 (`LongMessageIntegrationTest`).

**Storing and publishing:** one transaction stores the message (ciphertext byte-for-byte plus routing metadata) and a
row in `message_outbox`. After the commit a publisher on a thread of its own sends an Avro record to
`cloak.messages.outbound`, keyed by the recipient's `sub`, and deletes the row once Kafka has confirmed the record. The
record holds the message id, the recipient's `sub` and the device number, never the ciphertext. A poll every second
picks up what is left: a failed send is tried again after 5 s, and what a stopped server was sending after at most 60 s.
So with Kafka down messages are still stored and accepted, and live delivery catches up later. A record can be
published twice, and none is lost (`OutboxIntegrationTest`).

**Repeated messages:** a message with the id, sender and recipient device of a stored one is the same message. It is
answered `accepted`, and the first copy stays and is not published again. Only when the stored copy was made for a key
since replaced, and the repeat names the current one, does the repeat take its place. An id stored for another sender,
recipient or device is answered `rejected` (`RepeatedMessageIntegrationTest`).

**Receipt frame (server → sender):** `{ "type": "receipt", "messageId": …, "outcome": … }` answers a frame on the
connection that sent it, never on the sender's other connections (`MessageReceiptIntegrationTest`). `messageId` is
repeated as received. `accepted` is sent once the message is committed and never waits for Kafka;
`recipientKeysChanged` when `toIdentityKey` is out of date; `rejected` when the frame fails validation. A frame
without a `messageId` gets none, and nor does one that closes the connection (a frame that cannot be parsed,
ciphertext that is not base64, an id that is not a UUID) or one that could not be stored.

**When a message cannot be stored** the connection closes, and the close code says whether trying again helps
(`DatabaseOutageIntegrationTest`). Frames answered before keep their receipts; frames behind it are not looked at.

| Close code | Why | What the app does |
|------------|-----|-------------------|
| 4503 (private: Apple's URLSession reports the registered 1013 as 1005, "no code") | It may pass: the database cannot be reached or drops the connection, no connection is free, a statement or lock timeout, a deadlock or serialization failure (`DeliveryOutages`) | Keeps the message and sends it again later with the same id |
| 1011 | Anything else: a missing right, a broken constraint, a bug, and also a frame that cannot be read or an id that is not a UUID | Counts a failed try |

For a 4503 the server logs one warning with the message id, the exception's class and the SQLState, under the frame's
trace id; the frame's span and timer (`cloak.ws.ingest`) carry the error. If the connection cannot be closed with 4503, it
is closed with 1011. Spring logs a 1011 as an error with a stack trace.

Receipts and deliveries share each session through Spring's `ConcurrentWebSocketSessionDecorator` (send limit 10 s,
buffer 512 KiB). The limits are checked only when a frame is sent while another write is under way; a session found over
either is closed then. Any other failed send closes it too, because the failure may be of an earlier buffered frame,
which is then gone (`SessionFrameSender`). The app reconnects by itself and fetches the backlog after every connect,
which brings the message. A `messageId` is logged only if it is a UUID, also when a bad one closes the connection. A
frame that cannot be read (one that cannot be parsed, or with ciphertext missing or not base64) closes the connection
with a fixed message in the log and the trace, quoting nothing from it.

**Delivery frame (server → recipient):** the consumer reads the message a record names from the database and sends
`{ messageId, toSub, fromSub, toDeviceId, fromDeviceId, messageType, conversationId,
ciphertext(base64) }` to every open WebSocket session of the recipient. `fromSub` is the
server-stamped sender `sub` (not client-supplied); `conversationId` is forwarded unchanged from
the validated inbound frame. A message that is no longer stored, or was made for a key the recipient has since
replaced, is not delivered. Delivery is at least once: a client has to skip an id it has already stored (the
app does, and confirms it again).

**When delivery fails** (`DeliveryFailureIntegrationTest`, `DatabaseOutageIntegrationTest`):

| Failure | What happens |
|---------|--------------|
| The database or the Schema Registry is down, or the registry refuses the server (401, 403, 408, 429); also a lock or statement timeout, a deadlock or a serialization failure in the database | The record is tried again every 5 s and not set aside, for as long as Kafka keeps it: about 1 hour. After that the backlog brings the message |
| The record cannot be decoded | It goes straight to `cloak.messages.dlq` |
| Anything else | Three tries, 1 s and 2 s apart, then `cloak.messages.dlq` |
| One of the recipient's connections fails | That connection is closed; the others still get the message, and the record is not repeated |

A record that is set aside keeps its key and value unchanged. Its headers say where it came from and the class of the
error, never the error's message, which can name people. The records after it go on, and its message stays in the
backlog.

**Auth model:** JWKS-validated Keycloak tokens (issuer `http://localhost:8081/realms/cloak`,
audience `cloak-api`, RS256 only, `exp`/`nbf` with 60 s clock skew: `cloak.auth.clock-skew`,
at most 60 s). `TokenRejectionIntegrationTest` and `ExpiredTokenIntegrationTest` prove a wrong
audience, a wrong issuer, an altered signature, `alg: none` and an expired token each get 401. The
issuer (`KEYCLOAK_ISSUER_URI`) and the realm's key URL
(`KEYCLOAK_JWK_SET_URI`, defaulting to the issuer's) are configured apart, so the server makes no
call to Keycloak at start: it starts while Keycloak is down and fetches the keys with the first
token. Until Keycloak answers, valid tokens get 401 (not yet 503: roadmap H2), and each such
request logs an error. Local-dev seed users `alice` / `bob` (password `dev-local-only`) are available
via the seeded realm (`iam/realm/cloak-realm.json`).

### `GET /v1/messages`

Stateless, keyset-paginated pull of the caller's message backlog — the backstop for a recipient
that missed the live `/ws` delivery (thread closed, app not running). Not a re-readable archive:
once a client decrypts a message the Double Ratchet advances and that ciphertext can never be
decrypted again, so the device confirms what it has saved (`POST /v1/messages/saved`) and the server deletes it. Until
then, or for 30 days, a message is returned. See `docs/contracts/slice3-message-history.md`.

```
Authorization: Bearer <Keycloak access token>
GET /v1/messages?cursor=<opaque>&limit=<n>
```

The recipient is always the authenticated JWT `sub` — there is no caller-supplied recipient
parameter. `cursor` is the opaque token from the last successfully-consumed message's `cursor`
field (omit to start from the beginning); `limit` defaults to 50 and is server-capped at 200
regardless of what the caller requests.

```
→ 200 { "data": { "messages": [ { "messageId": "uuid", "fromSub": "<sub>", "fromDeviceId": 1,
                  "toDeviceId": 1, "messageType": 3, "conversationId": "<sha256 hex>",
                  "ciphertext": "<base64>", "cursor": "<opaque>" } ],
                  "hasMore": false, "hasMessagesForEarlierKeys": false,
                  "messagesExpiredAt": null },
        "errors": null, "traceId": "<id>" }
```

Messages are ordered by `(created_at, id)` — server insertion order, never the sender-authoritative
`sentAt` (which lives encrypted inside the payload and the server cannot read). `cursor` encodes
`(created_at, id)`; no global `bigserial` is exposed to clients (it would leak system-wide message
volume). The server keeps no per-client "last delivered" pointer — every call is a self-contained
page driven by the caller-supplied `cursor`; the client alone tracks its high-water mark. Rows
younger than `cloak.messages.backlog-settle-lag` (default `3s`) are withheld so a late-committing
row can never land behind a cursor already handed out.

A message made for an identity key the caller's device has since replaced (the sender's `toIdentityKey` differs from the
key of the caller's device with that number, or there is no such device) is never returned: nobody can open it.
`hasMessagesForEarlierKeys` is `true` on every page while any such message is stored, whatever the cursor and the settle
window. A message stored without a key is returned as before (`EarlierKeysBacklogIntegrationTest`).

**Expiry:** an hourly job deletes messages stored more than 30 days ago, on the database clock.
`messagesExpiredAt` is the time of the latest such deletion of a message the caller's device could still have opened, or
`null`. It is the same on every page, and a new identity key sets it back to `null`. The app confirms each
message once it is saved, and one it cannot open once the user has been told. A message saved but not confirmed for 30
days still expires and is reported (`MessageExpiryIntegrationTest`).

### `POST /v1/messages/saved`

A device says which messages it has saved, and the server deletes its copies. See
`docs/contracts/feature4-saved-messages.md`.

```
Authorization: Bearer <Keycloak access token>
Content-Type: application/json

{ "deviceId": 1, "messageIds": [ "<uuid>", … ] }

→ 204 No Content     whether or not there was anything to delete
→ 400 Bad Request    (code INVALID_REQUEST) when deviceId is missing or below 1, or messageIds is not 1 to 200 UUIDs
                     (code MALFORMED_REQUEST) when the body cannot be read
→ 401 Unauthorized   when the token is missing, expired, or fails audience validation
```

Only copies addressed to the token's `sub` and to `deviceId` are deleted. Other ids are ignored, and the response does
not say so, so repeating a request is safe. After a 400 nothing is deleted (`SavedMessagesIntegrationTest`).

## Local smoke test

With the infra (`./dev.sh up`, from repo root) and the server (`./gradlew bootRun`) running,
[`scripts/smoke.sh`](scripts/smoke.sh) drives the local flow using the local-only `dev-cli`
client that `../iam`'s `setup` creates (users `alice`/`bob`, password `dev-local-only`):

```bash
./scripts/smoke.sh health            # GET /actuator/health
./scripts/smoke.sh me alice          # /v1/me with no token (401) then a valid one (200 + sub)
./scripts/smoke.sh token alice       # print a raw access token (for Postman / curl)
./scripts/smoke.sh roundtrip "hi"    # full alice -> bob WebSocket round-trip
```

Deps: `curl`, `jq`, `python3`; `roundtrip` also needs [`websocat`](https://github.com/vi/websocat)
(`brew install websocat`). For Postman: GET `http://localhost:8080/v1/me` with a Bearer token from
`token`, or open a WebSocket request to `ws://localhost:8080/ws` with an `Authorization: Bearer`
header.

The **recipient must be connected when the sender sends** to see the message live. Otherwise it waits in the database
for `GET /v1/messages`.

## Architecture

Hexagonal + DDD under mandatory TDD, as Keel's `keel-spring-boot` skills teach it (architecture, domain model,
use cases and adapters, persistence, events, resilience, observability, testing, …); they load on their own when
Claude edits this folder. `CLAUDE.md` lists them and adds Cloak's domain map and privacy guardrails.
