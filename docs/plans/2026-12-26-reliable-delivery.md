# Reliable delivery (server) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Sending a message again is safe, a stored message survives crashes and outages until its device has saved it or
30 days have passed, and the server then deletes it.

**Architecture:** The message and an outbox row are stored in one transaction. One publisher thread per server, woken by the
commit and by a poll every second, sends a small Kafka record that names the message; the consumer reads the stored copy
and delivers it. `POST /v1/messages/saved` and an hourly job delete messages, and the outbox row goes with its message.

**Tech Stack:** Java 25, Spring Boot 4, Spring Kafka with Confluent Avro, Postgres 18 + Flyway, Micrometer, Testcontainers.

**Spec:** `docs/specs/changes/2026-12-26-reliable-delivery/design.md` (+ its deltas in `specs/`)

**Change:** `docs/specs/changes/2026-12-26-reliable-delivery/`

## Pinned inputs

| Input | Version | Commit |
|-------|---------|--------|
| `docs/specs/changes/2026-12-26-reliable-delivery/design.md` | 1.3 | `566631e73eb6` |
| `docs/specs/changes/2026-12-26-reliable-delivery/specs/messaging/spec.md` | — | `47f8c3ff0791` |
| `docs/specs/changes/2026-12-26-reliable-delivery/specs/message-history/spec.md` | — | `47f8c3ff0791` |
| `docs/specs/changes/2026-12-26-reliable-delivery/specs/device-keys/spec.md` | — | `47f8c3ff0791` |
| `docs/specs/changes/2026-12-26-reliable-delivery/specs/observability/spec.md` | — | `47f8c3ff0791` |
| `docs/specs/capabilities/messaging/spec.md` | — | `47f8c3ff0791` |
| `docs/specs/capabilities/message-history/spec.md` | — | `47f8c3ff0791` |
| `docs/specs/capabilities/device-keys/spec.md` | — | `47f8c3ff0791` |
| `docs/specs/capabilities/observability/spec.md` | — | `47f8c3ff0791` |
| `docs/contracts/feature4-saved-messages.md` | 1.2 | `cccfe40bb4df` |
| `docs/contracts/slice3-message-envelope.md` | 1.5 | `cccfe40bb4df` |
| `docs/contracts/slice3-message-history.md` | 1.4 | `cccfe40bb4df` |
| `docs/contracts/slice1-device-key-bundle.md` | 1.1 | `47f8c3ff0791` |

## Scenario coverage

| Capability / Scenario | Task | Test | Tag |
|-----------------------|------|------|-----|
| `messaging` / Published record is keyed by recipient | Task 2 | `MessagePublishIntegrationTest.publishedRecord_isKeyedByRecipient_withoutCiphertext` | `spec:messaging/published-record-is-keyed-by-recipient` |
| `messaging` / Kafka outage delays live delivery only | Task 2 | `OutboxIntegrationTest.kafkaOutage_messageIsAccepted_andPublishedAfterwards` | `spec:messaging/kafka-outage-delays-live-delivery-only` |
| `messaging` / Server stop before publishing | Task 2 | `OutboxIntegrationTest.rowLeftBehindByStoppedServer_isPublished` | `spec:messaging/server-stop-before-publishing` |
| `messaging` / Recipient's open session receives the message | existing, Task 2 | `RoundTripIntegrationTest.aliceToBob_deliveredOverWebSocket_envelopeFieldsCorrect` | `spec:messaging/recipient-s-open-session-receives-the-message` |
| `messaging` / Closed session is skipped | existing, Task 2 | `OutboundMessageConsumerTest.closedSession_isSkipped` | `spec:messaging/closed-session-is-skipped` |
| `messaging` / Failing session does not block others | existing, Task 2 | `OutboundMessageConsumerTest.failingSession_doesNotAbortDeliveryToOthers` | `spec:messaging/failing-session-does-not-block-others` |
| `messaging` / Saved message is not delivered again | Task 4 | `SavedMessagesIntegrationTest.recordReadAgainAfterConfirmation_isNotDelivered` | `spec:messaging/saved-message-is-not-delivered-again` |
| `messaging` / Message for replaced keys is not delivered | Task 2 | `DeliverableMessageIntegrationTest.messageForReplacedKeys_isNotDeliverable` | `spec:messaging/message-for-replaced-keys-is-not-delivered` |
| `messaging` / Outage delays delivery | Task 3, final review | `DatabaseOutageIntegrationTest.databaseOutage_recordIsDeliveredAfterwards_notSetAside` | `spec:messaging/outage-delays-delivery` |
| `messaging` / Failing record is set aside | Task 3 | `DeliveryFailureIntegrationTest.recordFailingEveryTry_isSetAside_andTheNextIsDelivered` | `spec:messaging/failing-record-is-set-aside` |
| `messaging` / Undecodable record is set aside | Task 3 | `DeliveryFailureIntegrationTest.undecodableRecord_isSetAsideAtOnce_andTheNextIsDelivered` | `spec:messaging/undecodable-record-is-set-aside` |
| `messaging` / Repeated message is accepted once | Task 1 | `RepeatedMessageIntegrationTest.repeat_isAccepted_andTheFirstCopyIsKept` | `spec:messaging/repeated-message-is-accepted-once` |
| `messaging` / Repeats at the same moment | Task 1 | `RepeatedMessageIntegrationTest.repeatsAtTheSameMoment_bothAccepted_oneCopy` | `spec:messaging/repeats-at-the-same-moment` |
| `messaging` / Repeat made for new keys replaces the old copy | Task 1 | `RepeatedMessageIntegrationTest.repeatForNewKeys_replacesTheOldCopy` | `spec:messaging/repeat-made-for-new-keys-replaces-the-old-copy` |
| `messaging` / Another sender's id is rejected | Task 1 | `RepeatedMessageIntegrationTest.anotherSendersId_isRejected_andTheMessageIsUnchanged` | `spec:messaging/another-sender-s-id-is-rejected` |
| `messaging` / Long message is delivered | Task 7 | `LongMessageIntegrationTest.frameOf64Kb_isDelivered_andTheConnectionStaysOpen` | `spec:messaging/long-message-is-delivered` |
| `message-history` / Confirmed message is deleted | Task 4 | `SavedMessagesIntegrationTest.confirmedMessage_isDeleted` | `spec:message-history/confirmed-message-is-deleted` |
| `message-history` / Another user's message is kept | Task 4 | `SavedMessagesIntegrationTest.anotherUsersMessage_isKept_withTheSameAnswer` | `spec:message-history/another-user-s-message-is-kept` |
| `message-history` / Another device's copy is kept | Task 4 | `SavedMessagesIntegrationTest.anotherDevicesCopy_isKept` | `spec:message-history/another-device-s-copy-is-kept` |
| `message-history` / Repeated confirmation succeeds | Task 4 | `SavedMessagesIntegrationTest.repeatedConfirmation_succeeds` | `spec:message-history/repeated-confirmation-succeeds` |
| `message-history` / Malformed confirmation is rejected | Task 4 | `SavedMessagesIntegrationTest.malformedConfirmation_returns400_andDeletesNothing` | `spec:message-history/malformed-confirmation-is-rejected` |
| `message-history` / Unauthenticated confirmation is rejected | Task 4 | `SavedMessagesIntegrationTest.noToken_returns401` | `spec:message-history/unauthenticated-confirmation-is-rejected` |
| `message-history` / Old message is deleted | Task 5 | `MessageExpiryIntegrationTest.messageOlderThan30Days_isDeleted` | `spec:message-history/old-message-is-deleted` |
| `message-history` / Newer message is kept | Task 5 | `MessageExpiryIntegrationTest.newerMessage_isKept` | `spec:message-history/newer-message-is-kept` |
| `message-history` / Backlog tells of expired messages | Task 5 | `MessageExpiryIntegrationTest.backlog_givesTheTimeOfTheLatestExpiry` | `spec:message-history/backlog-tells-of-expired-messages` |
| `message-history` / No expiry is reported without one | Task 5 | `MessageExpiryIntegrationTest.noExpiry_reportsNull` | `spec:message-history/no-expiry-is-reported-without-one` |
| `message-history` / Expired message for earlier keys is not reported | Task 5 | `MessageExpiryIntegrationTest.expiredMessageForEarlierKeys_isNotReported` | `spec:message-history/expired-message-for-earlier-keys-is-not-reported` |
| `message-history` / New keys clear the expiry time | Task 5 | `MessageExpiryIntegrationTest.newIdentityKey_clearsTheTime` | `spec:message-history/new-keys-clear-the-expiry-time` |
| `device-keys` / Bundle is published | existing | `DeviceKeyRegistryIntegrationTest.publishesBundle_persistsDeviceAndPrekeys` | `spec:device-keys/bundle-is-published` |
| `device-keys` / Republishing does not duplicate the device | existing | `DeviceKeyRegistryIntegrationTest.rePublish_isIdempotent_noDuplicateDevice` | `spec:device-keys/republishing-does-not-duplicate-the-device` |
| `device-keys` / Malformed bundle is rejected | existing | `DeviceKeyRegistryIntegrationTest.wrongLengthKey_returns400_andStoresNothing` | `spec:device-keys/malformed-bundle-is-rejected` |
| `device-keys` / Unauthenticated publish is rejected | existing | `DeviceKeyRegistryIntegrationTest.noToken_returns401` | `spec:device-keys/unauthenticated-publish-is-rejected` |
| `device-keys` / Bundles published at the same moment do not mix | Task 6 | `ConcurrentRegistrationIntegrationTest.twoBundlesAtOnce_oneIsStoredWhole_theOtherGets409` | `spec:device-keys/bundles-published-at-the-same-moment-do-not-mix` |
| `observability` / Stuck publishing shows as age | Task 2 | `OutboxIntegrationTest.oldestAge_growsWhileStuck_andReturnsToZero` | `spec:observability/stuck-publishing-shows-as-age` |
| `observability` / Dead-lettered record is counted | Task 3 | `DeliveryFailureIntegrationTest.recordSetAside_isCounted` | `spec:observability/dead-lettered-record-is-counted` |

## Global Constraints

- A message is deleted only when its own device confirms it, when it is 30 days old, or when a repeat made for the
  recipient's current key replaces it.
- No `sub`, key or ciphertext in a log, metric, trace, error, Kafka header or outbox row. Message ids are allowed in logs once
  they are known to be UUIDs, never as a metric label.
- "accepted" is sent after the commit and never waits for Kafka.
- Values from the design: poll every 1 s; 3 tries, then `cloak.messages.dlq`; outbound retention 1 hour, dead letters 7 days;
  at most 200 ids; expiry 30 days, checked hourly; frames of 64 KB (65,536).
- Time comes from the database clock (`now()`), as the settle window does. Tests back-date rows instead of waiting.
- No new library dependency.
- Paths below are relative to `server/src/main/java/com/cloak/server/` for code, and to
  `server/src/integrationTest/java/com/cloak/server/` for tests ending in `IntegrationTest`, unless they start with a
  top-level folder.
- Targeted run, in `server/`: `./gradlew integrationTest --tests '*<Class>'` or `./gradlew test --tests '*<Class>'`. Full
  check: `./gradlew check` (needs Docker). Never two Gradle runs at once. The integration tests share their containers, and
  several Spring contexts can be running at once, so a test never assumes that its own context's publisher sent a row.
- Every task starts with `keel-specs pins docs/plans/2026-12-26-reliable-delivery.md` and ends with `./gradlew check` green and a
  commit. Existing tests that a task breaks are updated in that task, keeping what they prove.
- `CLAUDE.md` files are changed only in Task 7, and only as listed there.
- Server rules digest (`.claude/rules/server/server.md`), verbatim:
  - The domain package is pure Java (no Spring, Jakarta, Jackson, JDBC); ArchUnit enforces it.
  - Collaborators are constructor-injected configured beans; never build clients inline.
  - Aggregate writes go through a commit helper: persist in a transaction, publish after commit.
  - Every outbound call has timeouts; HTTP dependencies use declarative @Retry + @CircuitBreaker (transient failures only).
  - Every REST response is a WrappedResponse {data, errors[], traceId}.
  - When the product has login, the acting user is the validated JWT sub, never a payload field.
  - No secrets, tokens, PII or user content in logs, metrics, traces or errors.
  - TDD with @SpringBootTest on Testcontainers + WireMock containers; tag scenario tests spec:<capability>/<scenario-slug>.
  - Run ./gradlew check before reporting done.
- Postgres rules digest (`.claude/rules/db/postgres.md`), verbatim:
  - `db/migrations/` is the only source of the schema: Flyway, `V<n>__<verb>_<thing>.sql`, forward-only, immutable once merged.
  - Migrations run under Flyway's `lock_timeout` (never raise or clear it); constraints and foreign keys go in `NOT VALID` then `VALIDATE`; backfill in batches; indexes on populated tables `CONCURRENTLY` in their own migration.
  - Destructive changes follow expand, migrate, contract.
  - Keys are `bigint GENERATED ALWAYS AS IDENTITY`, or `uuid DEFAULT uuidv7()` when the id leaves the service.
  - `timestamptz`, `text` + `CHECK`, `numeric` or minor-unit `bigint` for money, `jsonb` never `json`, no `enum` types.
  - `NOT NULL` and constraints in the database, in the same migration as the column; index every foreign key.
  - Large tables are partitioned when created; retention drops partitions.
  - Two roles: owner (Flyway, DDL) and app (DML only). The server never connects as the owner.
  - Reference users by token `sub` only; no PII, no speculative columns or indexes.
  - Run the migrations against a clean container and inspect the result before reporting done.
- Kafka rules digest (`.claude/rules/queue/kafka.md`), verbatim. Until R4, Cloak's topics stay in `create-topics.sh` and
  `KafkaTopicsConfig`, its schema in `server/src/main/avro/`, and the dead-letter topic is `cloak.messages.dlq`:
  - Topics are code, declared only in `queue/topics.sh` with partitions, retention and cleanup; the broker never auto-creates one. Removing a line never deletes the topic.
  - Names are `cloak.<domain>.<event>`: lower kebab-case parts, no `_`, the event a past-tense fact (`order-placed`). Every topic gets `<topic>.dlq` unless `--no-dlq`; add `.retry` topics only when a consumer uses them.
  - Key by the entity whose order matters (`--key orderId`); order holds only within a partition. Size partitions up front: raising them later moves keys. Never key by personal data.
  - One Avro schema per topic value in `queue/schemas/`, the only copy; servers generate classes from it. Producers never register schemas (`auto.register.schemas=false`); `../dev.sh up` and CI do.
  - Every subject is `BACKWARD_TRANSITIVE`, checked by `dev.sh up` against the local registry and by CI against the schema's git history.
  - Evolve by adding fields with defaults; never rename or retype a field. A breaking change is a new topic (or versioned event name) plus a migration.
  - `lib/topics-lib.sh` is Keel's and `keel upgrade` replaces it; run `sh lib/topics-lib.sh check cloak` after editing `topics.sh` or `schemas/`.

## Review Focus

1. The server dies after claiming outbox rows: they must be claimable again, not stuck. Task 2: `expiredClaim_isTakenOver`.
2. Records published before the upgrade still carry the old fields: they must be read and delivered. Task 2:
   `recordFromBeforeTheUpgrade_isStillRead`.
3. Bob confirms a message that is still waiting to be published: nothing may fail or be delivered. Task 4:
   `confirmedBeforePublishing_removesTheOutboxRow_andPublishingGoesOn`.
4. Alice's repeat arrives after Bob confirmed and the copy is gone: it must be accepted, not rejected. Task 4:
   `repeatAfterConfirmation_isAcceptedAndStoredAgain`.
5. A dead-lettered record must not name people in its headers or in the log. Task 3:
   `recordSetAside_namesNobodyInHeadersLogOrTrace`.

## Living-plan log

| Date | Type | Note |
|------|------|------|
| 2026-12-27 | Ruling | Task 1: a repeat that names no key is accepted and never replaces the stored copy; step 3.4 applies only to a repeat naming the current key. Design 1.2 and the contract say so. |
| 2026-12-27 | Ruling | the lock order of routing (device, message) and expiry (message, device) may differ only when a 30-day-old message is repeated while it expires; Task 5 locks the devices first or shows it cannot deadlock — cheap to settle there — if wrong, one repeat fails and the app sends it again. |
| 2026-12-27 | Ruling | Task 1: review minors 1 to 3 go into fix round 1 — they are one-line changes in the same code, and minor 3 guards against a silent loss — costs nothing if wrong. |
| 2026-12-27 | minor (deferred) | Task 1: running out of insert attempts in `save` is untested (needs four deletions in a row). |
| 2026-12-27 | minor (deferred) | Task 1: the rollback when the replacement insert stores no row is untested; a temporary BEFORE INSERT trigger could force it. |
| 2026-12-27 | Ruling | Task 2: test renamed to rowLeftBehindByStoppedServer_isPublished (Checkstyle); plan's coverage table follows — cosmetic. |
| 2026-12-27 | Ruling | Task 2 concern "Schema Registry that hangs" goes to Task 3: set a timeout on the registry client there — it owns outages — at worst a duplicate until then. |
| 2026-12-27 | minor (deferred) | Task 2: poll, claim and age gauge may export small traces of their own every second (not measured); check in Task 7's acceptance, filter if real. |
| 2026-12-27 | Ruling | Task 2: review minors 1 to 5 go into fix round 1 with the Important one — small, same code, and they concern outages and shutdown — costs a longer round if wrong. The age is refreshed by the scheduled poll and the gauge reads the cached value. |
| 2026-12-27 | minor (deferred) | Task 2: with producer metadata but a cluster id lookup that keeps failing, each send of a batch could block 5 s, past the 40 s estimate — duplicates at worst (untested, unlikely). |
| 2026-12-27 | Ruling | Task 5 must keep a long expiry run from delaying the outbox poll (they may share one scheduler thread): check spring.task.scheduling.pool.size or virtual threads there. |
| 2026-12-27 | minor (deferred) | Task 2: the 5 s admin limit also bounds topic creation at startup; a slow broker could leave an attempt unfinished until the next start (create-topics.sh creates them too). |
| 2026-12-27 | minor (deferred) | Task 2: the age gauge keeps its last value while the database is down. |
| 2026-12-27 | Ruling | Task 3: EOFException and Avro's InvalidNumberEncodingException are not outages although they are IOExceptions — a truncated record would otherwise block its partition for ever — if wrong, a record cut off by an outage is set aside and stays in the backlog. |
| 2026-12-27 | Ruling | Task 3: cloak.messages.dlq gets segment.ms of 1 day (86400000), so 7 days' retention means about 8 days at most and not 14 — the record names a recipient — costs a few small segments. |
| 2026-12-27 | Ruling | Task 3: registry answers 401, 403, 408 and 429 count as outages (wait), other 4xx such as 404 set the record aside — wrong credentials or throttling are not the record's fault, and would empty the topic into the dead letters — if wrong, live delivery waits, with warnings in the log, until the setting is fixed; the backlog still serves the messages. |
| 2026-12-27 | Ruling | Task 3: review minors 3 (server-side SQLStates such as 53xxx and 57P01 count as outages) and 4 (ThreadLocal cleared) go into fix round 1 — 3 can wrongly set records aside in a long database outage, which the spec forbids. |
| 2026-12-27 | minor (deferred) | Task 3: no pgjdbc socketTimeout, so a frozen database can hold the consumer past max.poll.interval.ms and delay a stop (redelivered, not lost); it is a setting for the whole server and predates the change. |
| 2026-12-27 | minor (deferred) | Task 3: Hikari connection-timeout is the default 30 s, so a stop during a real database outage can take that long. |
| 2026-12-27 | minor (deferred) | Task 3: the registry client 7.6.0 does not retry; an upgrade to 8.x needs max.retries 0 or the send budget breaks. |
| 2026-12-27 | minor (deferred) | Task 3: topic settings are applied at start only; with Kafka down then, the old retention stays until the next start or create-topics.sh. |
| 2026-12-27 | minor (deferred) | Task 3: AvroLengths has no depth limit for self-referencing schemas; neither envelope schema is recursive. |
| 2026-12-27 | Ruling | Task 4: review minors 1 to 3 go into fix round 1 (fixed lock order, delivery after a repeat, several rows in one deletion) — small and in the same code. |
| 2026-12-27 | Ruling | Task 4: a late confirmation of a copy since replaced for new keys would delete the new copy — no contract change; part 2 (app) must drop pending confirmations when the device's keys change. The server neither delivers nor lists copies for old keys, so only a confirmation in flight across a key change could do it — if wrong, one message a sender repeated in that moment is lost to the recipient. CARRY INTO PART 2'S DESIGN. |
| 2026-12-27 | minor (deferred) | Task 4: message ingest (/ws) uses the lenient UUID.fromString too, so a malformed messageId is stored under another id than the one written; predates the change, Cloak's app always sends well-formed ids. |
| 2026-12-27 | Ruling | Task 5: a batch is three statements in one transaction (devices locked first, in id order), not one — the single statement failed against a concurrent repeat — subject to the review. |
| 2026-12-27 | Ruling | Task 5: approved, but minors 1 to 5 and 7 get one fix round — the job deletes for good, and a wrong setting could delete everything — costs one short round. |
| 2026-12-27 | minor (deferred) | Task 5: a sender can wait up to 2 s behind an expiry batch that itself waits for another device; past the limit the frame gets no receipt and is sent again. |
| 2026-12-27 | minor (deferred) | Task 5: if the 500 oldest due messages are all locked, newer due ones wait for the next run. |
| 2026-12-27 | Ruling | Task 5: possible flake in MessageExpiryIntegrationTest.runEndsAfterItsBatch (stubbing a spy that the running job may be calling) is fixed in Task 7. |
| 2026-12-27 | Ruling | Task 6: PESSIMISTIC_FORCE_INCREMENT in place of the optimistic mode, INSERT … ON CONFLICT for a new device, and logServerErrorDetail=false for the whole server are accepted, subject to the review — the first two give the 409 the spec asks for, the third keeps sub and key out of the log. |
| 2026-12-27 | minor (deferred) | Task 6: two identical first bundles can still give 500 instead of 409 when both pass the named constraint's check inside one INSERT (read, not reproduced); nothing mixes, a repeat succeeds. |
| 2026-12-27 | minor (deferred) | Task 6: fetching a bundle reads its keys in three statements without a device lock, so a registration in between can give the fetcher keys of two bundles; predates the change, stored keys stay whole. |
| 2026-12-27 | minor (deferred) | Task 6: Postgres's own container log still writes DETAIL lines with key values on a violation (log_error_verbosity); predates the change. |
| 2026-12-27 | Ruling | Task 6: two comment corrections (Flyway's connection is not covered by logServerErrorDetail; the version rises again on any changed device row) go into Task 7. |
| 2026-12-27 | Ruling | Task 7: approved; its wording findings (1 to 7) are fixed before the final review, since stale docs mislead — finding 8 (Tomcat counts characters, the contract says bytes) stands: no frame within the contract is refused, and frames are ASCII. |
| 2026-12-27 | Note | Task 7: app/README.md:161-166 says the live path skips a stored id, which is untrue until part 2: CARRY INTO PART 2. |
| 2026-12-27 | Note | Task 7: needs the USER's approval: server/CLAUDE.md Project notes ("Kafka records carry ciphertext and identifiers only", use-case list) — ask before or with the PR. |
| 2026-12-27 | Note | Task 7 step 7: ACCEPTANCE (today's app, temporary simulators, server at bf3ed20): chat both ways PASS; Kafka stopped, sent, "Sent" at once, 1 outbox row, arrived 5 s after Kafka started, outbox 0 PASS; 5,000 characters arrived PASS; next message on the same connection stored and sent PASS; saved endpoint 204/400/204/204 with right rows PASS; topic settings PASS; server log scan (subs, names, keys, ciphertext, words, tokens) 0 hits. |
| 2026-12-27 | Note | FOUND: app bug, predates this branch: after a 5,000-character message, the next message freezes the recipient's chat (main thread 100% in LazyVStack layout, ChatThreadView scrollToEnd/scrollTo), also after a restart when the chat is opened. Frame was ~7,200 characters, so the old 8,192 limit let it through too. Evidence: freeze-sample.txt, B-now.png here. Needs its own fix (bug, app); tell the user. |
| 2026-12-27 | Ruling | trace noise is real (about 2 root traces a second while idle: "task outboxPublisherJob.poll" and "connection") — filter it in this branch — it would bury real traces and cost storage. |
| 2026-12-27 | Change | Final review, fix round 1: server connections give up on a silent database after 10 s (`socketTimeout`); the database outage is tested by stopping and freezing a real Postgres; repeats and replacements are checked on the topic; `created_at` is the time of the insert (`clock_timestamp()`); V11 allows one outbox row per message; the age gauge is NaN while unknown. This settles the points deferred above on `socketTimeout` and on the age gauge. Contracts: saved messages 1.2 (drop unsent confirmations when the keys change), envelope 1.5 and history 1.4 (wording), pins refreshed. |
| 2026-12-27 | Ruling | Final review: V11 is edited in place for UNIQUE (message_id) — it is unmerged and I only applied it to throwaway databases — a developer database that already ran this branch would fail Flyway validation and need the user's decision. |
| 2026-12-27 | Ruling | Final review: Kafka record keeps toSub and toDeviceId — approved design; Feature 5 needs the device — two cleartext fields, already in the key and stored row, for 1 hour (7 days in dead letters). |
| 2026-12-27 | Ruling | Final review: all "Declined to judge" lines of the six reviews are accepted as given — each is an approved design choice, predates the branch, or is owned by R3, R4 or part 2 — a wrong one shows up in those items. |
| 2026-12-27 | minor (deferred) | Final review: one DELETE/UPDATE and commit per outbox row (only slows catching up after an outage); CompletableFuture on MessagePublisherPort (sends are pipelined in a batch); scattered @Value settings; delivery logic in the Kafka adapter (extract with the long-poll fallback); replaced-key condition repeated in SQL (look again in Feature 5); isolation.level (no transactional producer); two copies of the topic settings (R4); OTLP export check of the new metrics, dashboard panels and alerts (R3); failed-publish log line without message or trace id; two log lines a second during a database outage. |
| 2026-12-27 | minor (deferred) | Final review, round 2: `RepeatedMessageIntegrationTest.repeatForNewKeys_replacesTheOldCopy` shares the `cloak-server` consumer group with other test contexts and might time out; it has not. If it ever does, give the class its own `group-id`. |
| 2026-12-27 | minor (deferred) | Final review, round 2: two sentences of `server/README.md`, for the next change that touches it. Rolling back: the offset command worked only if it lists a new offset for each partition; if it says the group is not inactive, wait a minute and run it again (it exits 0 either way). Age gauge: `> N` is never true for `NaN`, so an alert also needs `x != x`, or `x unless x <= N`; `max_over_time` skips `NaN`. Nothing is deployed yet and there are no alerts. |
| 2026-12-27 | Note | Task 3's step text still describes the outage test as an injected exception; `DatabaseOutageIntegrationTest` replaced it with a real outage. |
| 2026-12-27 | Note | CARRY INTO PART 2: read `messagesExpiredAt` with and without fractional seconds; drop unsent confirmations when the device's keys change. |
| 2026-12-27 | Note | The user approved the two `server/CLAUDE.md` corrections (c6c1209). |
| 2026-12-27 | Note | Definition of done: all six reviewers approve at 83c1e8b (code, spec, Spring Boot, Postgres, Kafka, telemetry); check green there: 244 unit, 222 integration. |

---

### Task 1: A repeated message is one message

**Agent:** `keel-spring-boot:implementer`. **Skills:** `keel-spring-boot:persistence`,
`keel-spring-boot:use-cases-and-adapters`, `keel-spring-boot:testing`.

**Files:**
- Create: `port/output/message/SaveOutcome.java`, `adapter/output/database/message/MessageWriteQueries.java`
- Modify: `port/output/message/MessageRepositoryPort.java`, `adapter/output/database/message/MessageRepositoryAdapter.java`,
  `usecase/RouteMessageUseCase.java`
- Test: create `RepeatedMessageIntegrationTest.java`; modify `OutdatedRecipientKeysIntegrationTest.java` (its fake port)

**Interfaces:**
- Produces: `enum SaveOutcome { STORED, ALREADY_STORED, ID_TAKEN }`; `SaveOutcome MessageRepositoryPort.save(Message)`.

- [x] **Step 1: Write the failing tests** in `RepeatedMessageIntegrationTest`, routing through `RouteMessageUseCase` with random
  `sub`s, tagged as in the coverage table:
  - `repeat_isAccepted_andTheFirstCopyIsKept`: route id X with ciphertext `{1}`, then X with `{2}`; both outcomes are
    `ACCEPTED`, the stored ciphertext is `{1}`, `created_at` is unchanged, and `cloak.messages.routed` rose by 1.
  - `repeatsAtTheSameMoment_bothAccepted_oneCopy`: two threads released by one latch, 20 rounds with new ids; both
    `ACCEPTED`, one row each round.
  - `repeatForNewKeys_replacesTheOldCopy`: store X for key 1, register key 2, route X for key 2 with `{2}`; `ACCEPTED`, the
    stored key is key 2, the ciphertext `{2}`, and `created_at` is later than before.
  - `anotherSendersId_isRejected_andTheMessageIsUnchanged`: over `/ws` as alice and bob, following
    `MessageReceiptIntegrationTest`; the second sender gets `rejected`, and the row is unchanged.
  - `sameSenderOtherRecipient_isRejected` and `sameSenderOtherDevice_isRejected`: `InvalidFrameException`, row unchanged.
- [x] **Step 2: Run them.** Expected: FAIL; today the stored ciphertext is overwritten.
- [x] **Step 3: Implement `save`** in one transaction (`@Transactional`, joining the caller's), with `JdbcClient`:
  1. `INSERT … ON CONFLICT (id) DO NOTHING`; one row → `STORED`.
  2. Otherwise select the row `FOR UPDATE`. If it is gone (deleted meanwhile), go back to 1, at most 3 times, then throw
     `IllegalStateException` naming nothing.
  3. Another `sender_sub`, `recipient_sub` or `recipient_device_id` → `ID_TAKEN`.
  4. The stored `recipient_identity_key` is not null and is not the current `public_key` of that device → delete the row and
     insert the new one → `STORED`.
  5. Otherwise `ALREADY_STORED`.
- [x] **Step 4: Use it in `RouteMessageUseCase`:** `STORED` as today; `ALREADY_STORED` sends `ACCEPTED` and neither publishes nor
  counts; `ID_TAKEN` throws `InvalidFrameException("messageId belongs to another message")`, which the handler already answers
  with `rejected`.
- [x] **Step 5: Run** the new class, then `./gradlew check`. Expected: PASS.
- [x] **Step 6: Commit** `feat(server): a repeated message is stored and answered as one`.

### Task 2: Outbox, and delivery from the stored copy

**Agent:** `keel-spring-boot:implementer`. **Skills:** `keel-spring-boot:events-and-messaging`,
`keel-spring-boot:jobs-and-operations`, `keel-spring-boot:observability`, `keel-spring-boot:testing`,
`keel-kafka:producers-and-consumers`, `keel-kafka:topics-and-schemas`, `keel-postgres:migrations`,
`keel-postgres:schema-and-data`, `keel-otel:telemetry`.

**Files:**
- Create: `db/migrations/V11__create_message_outbox.sql`, `port/output/message/MessageOutboxPort.java`,
  `adapter/output/database/message/MessageOutboxAdapter.java`, `usecase/PublishOutboxUseCase.java`,
  `adapter/input/job/OutboxPublisherJob.java`, `common/config/SchedulingConfig.java` (`@EnableScheduling`)
- Modify: `server/src/main/avro/OutboundEnvelope.avsc`, `port/output/message/MessagePublisherPort.java`,
  `adapter/output/kafka/message/KafkaMessagePublisherAdapter.java`, `adapter/input/kafka/OutboundMessageConsumer.java`,
  `port/output/message/MessageRepositoryPort.java` and its adapter, `usecase/RouteMessageUseCase.java`,
  `server/src/main/resources/application.yml`
- Test: create `OutboxIntegrationTest.java`, `DeliverableMessageIntegrationTest.java`,
  `server/src/test/java/com/cloak/server/usecase/PublishOutboxUseCaseTest.java`; modify `MessagePublishIntegrationTest`,
  `SendLogPrivacyIntegrationTest`, `OutdatedRecipientKeysIntegrationTest`, `OutboundMessageConsumerTest`

**Interfaces:**
- Consumes: `SaveOutcome` from Task 1.
- Produces:
  - Table `message_outbox(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, message_id uuid NOT NULL REFERENCES
    encrypted_message (id) ON DELETE CASCADE, traceparent text CHECK (char_length(traceparent) <= 55), available_at
    timestamptz NOT NULL DEFAULT now(), created_at timestamptz NOT NULL DEFAULT now())`, with an index on `message_id`. The table
    is new and empty, so index and foreign key go in with it.
  - `MessageOutboxPort`: `void add(MessageId id)`; `List<OutboxEntry> claim(int limit, Duration lease)`;
    `void remove(long id)`; `void retryAfter(long id, Duration delay)`; `Duration oldestAge()` (zero when empty).
    `record OutboxEntry(long id, MessageId messageId, String recipientSub, int recipientDeviceId, String traceparent)`.
  - `CompletableFuture<Void> MessagePublisherPort.publish(OutboxEntry entry)`.
  - `Optional<Message> MessageRepositoryPort.findDeliverable(MessageId id)`: empty when the message is not stored, or names a key
    its device no longer has.
  - `OutboundEnvelope` with the fields `messageId`, `toSub`, `toDeviceId` only.
  - `PublishOutboxUseCase.publishPending()`; metrics `cloak.outbox.oldest.age` (gauge, seconds) and `cloak.outbox.failures`
    (counter).

- [x] **Step 1: Write the failing use-case tests** (`PublishOutboxUseCaseTest`, fakes for both ports):
  - `published_rowIsRemoved_onlyAfterTheAcknowledgement`: the row is still there until the future completes.
  - `failedPublish_rowIsKept_andTriedAgainAfter5Seconds`: `retryAfter(id, 5 s)` is called, and the failure counter rises.
  - `sendThatThrows_stopsTheBatch`: with 3 rows and the first `publish` throwing, the other two are not sent and all three get
    `retryAfter`; one call therefore never blocks for more than one `max.block.ms`.
  - `moreThanOneBatch_isPublishedInOrder`: 150 rows are published in id order.
- [x] **Step 2: Write the failing integration tests:**
  - `MessagePublishIntegrationTest.publishedRecord_isKeyedByRecipient_withoutCiphertext`: route a message; the record's key is the
    recipient, its fields are the three above, and the raw record bytes do not contain the 32 random ciphertext bytes.
  - `OutboxIntegrationTest`, in a context with `max.block.ms`, `request.timeout.ms` = 1000 and `delivery.timeout.ms` = 2000:
    - `kafkaOutage_messageIsAccepted_andPublishedAfterwards`: pause the broker container
      (`DockerClientFactory…pauseContainerCmd`, un-paused in `finally`), route; `ACCEPTED` within 1 s and the outbox row remains;
      after un-pausing, the record appears and the row goes.
    - `rowLeftBehindByStoppedServer_isPublished`: insert message and outbox row with SQL only, as if the server had stopped
      before its wake-up; the record appears.
    - `expiredClaim_isTakenOver`: the same with `available_at` one second ahead, which is what a claim by a dead server leaves.
    - `oldestAge_growsWhileStuck_andReturnsToZero`.
    - `liveMessage_isPublishedWithoutWaitingForThePoll`: with `cloak.outbox.poll-delay` = 1 h in its own context, `publishPending`
      is reached through the commit alone. Assert with a spy on the use case, not on Kafka, because other contexts also publish.
  - `DeliverableMessageIntegrationTest`: `messageForReplacedKeys_isNotDeliverable`, `messageNamingNoKey_isDeliverable`,
    `unknownMessage_isNotDeliverable`.
  - `OutboundMessageConsumerTest`: the frame is built from the stored message, whose fields differ from the record's where the
    record still has them; `notDeliverable_sendsNothing`; `recordFromBeforeTheUpgrade_isStillRead` decodes bytes written with the
    old schema (kept as a test resource) using the new class.
- [x] **Step 3: Run them.** Expected: FAIL to compile, then FAIL.
- [x] **Step 4: Implement storing.** `RouteMessageUseCase(MessageRepositoryPort, MessageOutboxPort, RecipientKeyLockPort,
  TransactionTemplate, MeterRegistry)` calls `add` in the transaction when the outcome is `STORED`. `add` requires a transaction
  (`MANDATORY`), stores the current W3C `traceparent` (null without a span) and publishes a Spring application event.
- [x] **Step 5: Implement publishing.**
  - `claim` is one statement: `UPDATE … SET available_at = now() + lease WHERE id IN (SELECT id … WHERE available_at <= now()
    ORDER BY id LIMIT … FOR UPDATE SKIP LOCKED) RETURNING …`, sorted by id afterwards. Batch 100, lease 60 s, which is longer than
    the 5 s block plus the 30 s delivery timeout.
  - `publishPending` claims, sends the whole batch in order, then waits for each future; no database transaction is open
    meanwhile. It repeats until a claim is empty or a send failed.
  - `OutboxPublisherJob` runs `publishPending` on one thread of its own, woken by `@TransactionalEventListener(AFTER_COMMIT)` and by
    `@Scheduled(fixedDelayString = "${cloak.outbox.poll-delay:1s}")`. A wake-up while it runs makes it run once more. An
    exception is logged by class and does not end the thread; shutdown waits for the running batch.
  - The adapter opens its span under the stored `traceparent`, so `TracingIntegrationTest` stays one trace.
- [x] **Step 6: Implement delivery.** The consumer calls `findDeliverable` and builds the same frame as today from the `Message`.
  Not deliverable: a debug line with the message id. The Avro schema loses the other fields.
- [x] **Step 7: Run** the new classes, `TracingIntegrationTest`, `TelemetryPrivacyIntegrationTest` and `RoundTripIntegrationTest`, then
  `./gradlew check`. Expected: PASS. `SendLogPrivacyIntegrationTest` needs another way to make a send fail, since the record is now
  small: a producer with a tiny `max.request.size`.
- [x] **Step 8: Commit** `feat(server,db): outbox, and live delivery from the stored message`.

### Task 3: Failed deliveries are set aside, outages are waited out

**Agent:** `keel-spring-boot:implementer`. **Skills:** `keel-spring-boot:events-and-messaging`, `keel-spring-boot:testing`,
`keel-kafka:producers-and-consumers`, `keel-kafka:topics-and-schemas`.

**Files:**
- Create: `common/config/KafkaConsumerConfig.java`, `common/config/DeliveryOutages.java`
- Modify: `common/config/KafkaTopicsConfig.java`, `server/src/main/resources/application.yml`, `queue/create-topics.sh`,
  `adapter/input/kafka/OutboundMessageConsumer.java` (states `concurrency = "1"`)
- Test: create `DeliveryFailureIntegrationTest.java`, `KafkaTopicSettingsIntegrationTest.java`,
  `server/src/test/java/com/cloak/server/common/config/DeliveryOutagesTest.java`

**Interfaces:**
- Consumes: `findDeliverable` from Task 2.
- Produces: `static boolean DeliveryOutages.isOutage(Throwable)`; counter `cloak.messages.dead_lettered`.

- [x] **Step 1: Write the failing tests.**
  - `DeliveryOutagesTest`: true for `DataAccessResourceFailureException`, `TransientDataAccessException`,
    `CannotCreateTransactionException`, and a `DeserializationException` caused by an `IOException` or by a registry
    `RestClientException` with status 5xx; false for a `DeserializationException` with any other cause (including registry 404) and for
    `IllegalStateException`. Causes are searched through the whole chain.
  - `DeliveryFailureIntegrationTest`, with its own consumer group in its own context and a spied `MessageRepositoryPort`:
    `recordFailingEveryTry_isSetAside_andTheNextIsDelivered` (`IllegalStateException` for one id: exactly 3 calls);
    `undecodableRecord_isSetAsideAtOnce_andTheNextIsDelivered` (bytes `{9, 9, 9}`; the dead letter has the same key and value bytes);
    `databaseOutage_recordIsDeliveredAfterwards_notSetAside` (`DataAccessResourceFailureException` for the first 5 calls);
    `recordSetAside_isCounted`; `recordSetAside_namesNobodyInHeadersLogOrTrace` (the exception's message holds the `sub`; no header value
    and no log line does).
  - `KafkaTopicSettingsIntegrationTest`: read with `AdminClient`, `cloak.messages.outbound` has `retention.ms` 3600000 and
    `segment.ms` 600000; `cloak.messages.dlq` has 1 partition and `retention.ms` 604800000; a topic that already exists is altered.
- [x] **Step 2: Run them.** Expected: FAIL; today a failing record is logged and skipped.
- [x] **Step 3: Implement.** `ErrorHandlingDeserializer` around the Avro one. `DefaultErrorHandler` with a back-off function:
  outage → every 5 s without limit (a test property shortens it); undecodable → none; anything else → 3 tries in all, 1 s then 2 s
  apart. `DeserializationException` must be taken off Spring's not-retryable list, or an outage of the registry goes straight to
  the dead letters. `DeadLetterPublishingRecoverer` to `cloak.messages.dlq`, partition 0, original key and value bytes, without the
  exception's message and stack trace headers; a failed dead-letter send leaves the record to be tried again.
- [x] **Step 4: Topics.** Set the values above in `KafkaTopicsConfig`, with `spring.kafka.admin.modify-topic-configs: true`. In
  `create-topics.sh`, `create` takes them as `--config` and then applies them with `kafka-configs.sh --alter`, so existing topics get
  them too.
- [x] **Step 5: Run** `bash -n queue/create-topics.sh` and `./gradlew check`. Expected: PASS.
- [x] **Step 6: Commit** `feat(server,queue): dead letters, waiting out outages, and topic retention`.

### Task 4: Saved messages are deleted

**Agent:** `keel-spring-boot:implementer`. **Skills:** `keel-spring-boot:api-and-errors`, `keel-spring-boot:persistence`,
`keel-spring-boot:use-cases-and-adapters`, `keel-spring-boot:testing`.

**Files:**
- Create: `usecase/ConfirmSavedMessagesUseCase.java`, `adapter/input/rest/messages/SavedMessagesController.java`,
  `adapter/input/rest/messages/SavedMessagesRequest.java`
- Modify: `port/output/message/MessageRepositoryPort.java` and its adapter
- Test: create `adapter/input/rest/messages/SavedMessagesIntegrationTest.java`

**Interfaces:**
- Consumes: `findDeliverable`, `MessageOutboxPort` and `PublishOutboxUseCase` from Task 2.
- Produces: `POST /v1/messages/saved` (contract `feature4-saved-messages.md`); `int MessageRepositoryPort.deleteSaved(String
  recipientSub, int deviceId, List<UUID> ids)`; counter `cloak.messages.confirmed` (raised by the number deleted).

- [x] **Step 1: Write the failing tests**, one per scenario in the coverage table, using the two request fixtures. The malformed
  cases are parameterised: an id that is not a UUID beside a valid stored one, a null id, 0 ids, 201 ids, no `messageIds`, no `deviceId`,
  `deviceId` 0; each gives 400 `INVALID_REQUEST`, does not echo the bad value, and keeps the stored message. 200 ids succeed. Also:
  - `recordReadAgainAfterConfirmation_isNotDelivered`: confirm, then hand the record to the consumer again; the open session gets no
    second frame.
  - `confirmedBeforePublishing_removesTheOutboxRow_andPublishingGoesOn`: claim a row, confirm its message, then `remove` and
    `retryAfter` on it do not fail, and the next message is published.
  - `repeatAfterConfirmation_isAcceptedAndStoredAgain`.
- [x] **Step 2: Run them.** Expected: FAIL with 404.
- [x] **Step 3: Implement.** One `DELETE … WHERE recipient_sub = :me AND recipient_device_id = :device AND id = ANY(:ids)`. Ids arrive
  as strings, and are parsed in the request type, which throws `IllegalArgumentException` with a fixed text. Answer 204.
- [x] **Step 4: Run** `./gradlew check`. Expected: PASS.
- [x] **Step 5: Commit** `feat(server): delete messages their device has saved`.

### Task 5: Undelivered messages expire

**Agent:** `keel-spring-boot:implementer`. **Skills:** `keel-spring-boot:jobs-and-operations`, `keel-spring-boot:persistence`,
`keel-spring-boot:testing`, `keel-postgres:migrations`, `keel-postgres:schema-and-data`.

**Files:**
- Create: `db/migrations/V12__add_device_messages_expired_at.sql`, `db/migrations/V13__index_message_created_at.sql`
  (`CONCURRENTLY`, alone in its file, like V10), `usecase/ExpireMessagesUseCase.java`, `port/output/message/MessageExpiryPort.java` with
  its adapter, `adapter/input/job/ExpireMessagesJob.java`
- Modify: `port/output/message/MessageHistoryQueryPort.java` and its adapter, `usecase/FetchMessageHistoryUseCase.java`,
  `adapter/input/rest/messages/MessageHistoryResponse.java`, `adapter/output/database/device/DeviceKeyRepositoryAdapter.java`,
  `docs/contracts/fixtures/slice3-message-history.json` (`"messagesExpiredAt": null`), `application.yml`
- Test: create `MessageExpiryIntegrationTest.java`

**Interfaces:**
- Produces: `device.messages_expired_at timestamptz` (null = never); `int MessageExpiryPort.expireBatch(Duration retention, int limit)`;
  `int ExpireMessagesUseCase.expireAll()`; `Instant MessageHistoryQueryPort.messagesExpiredAt(String recipientSub)` (nullable);
  response field `messagesExpiredAt`; counter `cloak.messages.expired`.

- [x] **Step 1: Write the failing tests**, one per scenario in the coverage table, back-dating `created_at` with SQL (30 days and 1
  minute; 29 days and 23 hours) and calling `expireAll()`. `backlog_givesTheTimeOfTheLatestExpiry` expires two messages in two runs, and
  covers one made for the current key and one that names no key. `newIdentityKey_clearsTheTime` also checks that publishing the same key
  again keeps the time. Also: `moreThanOneBatch_isDeletedInOneRun` (batch size 2 through a property, 5 rows),
  `outboxRowOfAnExpiredMessage_goesWithIt`, and `job_isScheduledHourly` (reads the `ScheduledTaskHolder`).
- [x] **Step 2: Run them.** Expected: FAIL to compile, then FAIL.
- [x] **Step 3: Implement.** One statement per batch: delete up to 500 rows picked by `created_at < now() - retention` in `created_at`
  order with `FOR UPDATE SKIP LOCKED`, then set `messages_expired_at = now()` on the devices of the deleted rows whose key is null or still
  the device's `public_key`. Repeat until a batch is not full. Settings: `cloak.messages.retention: 30d`,
  `cloak.messages.expiry-delay: 1h`, first run 1 minute after the start. Each run is timed, and counts what it deleted. The column is not
  mapped in `DeviceEntity`: JPA would write an old value back. The device adapter clears it with SQL when the identity key changes.
- [x] **Step 4: Run** `./gradlew check`. Expected: PASS.
- [x] **Step 5: Commit** `feat(server,db): undelivered messages expire after 30 days`.

### Task 6: Registrations at the same moment

**Agent:** `keel-spring-boot:implementer`. **Skills:** `keel-spring-boot:persistence`, `keel-spring-boot:api-and-errors`,
`keel-spring-boot:testing`, `keel-postgres:migrations`, `keel-postgres:schema-and-data`.

**Files:**
- Create: `db/migrations/V14__version_device.sql` (`version bigint NOT NULL DEFAULT 0`; `id` gets `DEFAULT uuidv7()`),
  `usecase/ConcurrentRegistrationException.java`
- Modify: `adapter/output/database/device/DeviceEntity.java`, `DeviceKeyRepositoryAdapter.java`, `common/web/GlobalExceptionHandler.java`
- Test: create `ConcurrentRegistrationIntegrationTest.java`; modify `GlobalExceptionHandlerTest`

**Interfaces:**
- Produces: 409 `CONFLICT` with the message "Another registration of this device was in progress. Please try again."

- [x] **Step 1: Write the failing tests**, where a second transaction holds the race open, as in
  `OutdatedRecipientKeysIntegrationTest.registrationDuringRouting_waits_andTheMessageKeepsTheOldKey`:
  - `twoBundlesAtOnce_oneIsStoredWhole_theOtherGets409`: over HTTP, for a device that exists; identity key, signed, Kyber and one-time
    prekeys all come from the bundle answered with 204.
  - `twoFirstBundlesAtOnce_oneIsStored_theOtherGets409`.
  - `sameBundleAgain_raisesTheVersion`, and `newDevice_hasATimeOrderedId` (`UUID.version()` is 7).
  - `keyOfAnotherUsersDevice_isNotAnsweredAsAConflict`: the unique `public_key` still answers as it does today.
- [x] **Step 2: Run them.** Expected: FAIL.
- [x] **Step 3: Implement.** `@Version Long version` (a wrapper, so that Spring Data sees a new entity), raised on every registration
  (`OPTIMISTIC_FORCE_INCREMENT`), a version-7 id, and the device row flushed before any prekey is deleted, so the later registration waits on
  the row. An optimistic lock failure, or a violation of `uq_device_owner_number` and of no other constraint, becomes
  `ConcurrentRegistrationException`.
- [x] **Step 4: Run** `./gradlew check`. Expected: PASS.
- [x] **Step 5: Commit** `feat(server,db): registrations at the same moment cannot mix`.

### Task 7: Long messages, documentation and acceptance

**Agent:** `keel-spring-boot:implementer`. **Skills:** `keel-spring-boot:use-cases-and-adapters`, `keel-spring-boot:testing`,
`keel-kafka:topics-and-schemas`, `keel-postgres:schema-and-data`.

**Files:**
- Modify: `adapter/input/websocket/WebSocketConfig.java`, `adapter/input/websocket/SessionFrameSender.java` (its comment on lost
  deliveries), `server/README.md`, `db/README.md`, `queue/README.md`, `docs/ENCRYPTION.md`, `docs/specs/product.md`
- Modify, with the user's approval of this plan: `queue/CLAUDE.md` (topics table and Project notes: dead letters, retention, what a
  record holds, awaited sends, no longer "Today a record that fails is logged and skipped"), `db/CLAUDE.md` (retention of
  `encrypted_message`, the `message_outbox` row, the device's expiry time)
- Test: create `LongMessageIntegrationTest.java`

- [x] **Step 1: Write the failing tests:** `frameOf64Kb_isDelivered_andTheConnectionStaysOpen` (exactly 65,536 characters, alice to bob, then a
  short message on the same connection; the test client's own buffer has to be raised too) and `frameOver64Kb_closesTheConnection`.
- [x] **Step 2: Run them.** Expected: the first FAILS with close code 1009, which confirms the 8 KB limit. If it passes, record that in the
  living-plan log and keep the test.
- [x] **Step 3: Implement** with a `ServletServerContainerFactoryBean` bean, `maxTextMessageBufferSize` 65,536.
- [x] **Step 4: Documentation.** Update the files above. `ENCRYPTION.md`: the diagram from storing to delivery, and the table of what each
  store holds (Kafka: no ciphertext). `product.md`: messages, backlog, and audit rows H1 and H3 marked done. Migrations V11 to V14 in
  `db/README.md`. The roadmap is updated at the archive step: feature 4 stays open for part 2.
- [x] **Step 5: Run** `./gradlew check` and `keel-specs coverage 2026-12-26-reliable-delivery`. Expected: both pass.
- [x] **Step 6: Commit** `feat(server): accept frames of 64 KB; docs for reliable delivery`.
- [x] **Step 7: Manual acceptance** (the controller, not the implementer): the design's steps on the alice and bob simulators, with
  containers and server started for this and stopped afterwards.
