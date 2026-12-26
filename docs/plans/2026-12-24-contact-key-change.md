# Contact key changes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A chat carries on when a contact gets new keys: refused messages are sent again by themselves, the chat shows a
notice, and "Sent" means the server has the message.

**Architecture:** Every message names the recipient identity key it was made for. The server compares it with the
registered one in the transaction that stores the message, and answers each frame with a receipt. In the app a
`ChatConnection`, which can outlive the chat screen, owns the socket, waits for receipts and sends again after a key
change; `SignalKeyStore` records each new key as a change that the chat shows.

**Tech Stack:** Java 25, Spring Boot 4, Postgres 18 + Flyway, Testcontainers; Swift 6, SwiftUI (iOS 17), libsignal,
GRDB/SQLCipher, Swift Testing.

**Spec:** `docs/specs/changes/2026-12-24-contact-key-change/design.md` (+ its deltas in `specs/`)

**Change:** `docs/specs/changes/2026-12-24-contact-key-change/`

## Pinned inputs

| Input | Version | Commit |
|-------|---------|--------|
| `docs/specs/changes/2026-12-24-contact-key-change/design.md` | 1.4 | `6c13011d2e1f` |
| `docs/specs/changes/2026-12-24-contact-key-change/specs/messaging/spec.md` | — | `4f6fe8bb9ebf` |
| `docs/specs/changes/2026-12-24-contact-key-change/specs/message-history/spec.md` | — | `1972058e18d4` |
| `docs/specs/capabilities/messaging/spec.md` | — | `4e109746a86e` |
| `docs/specs/capabilities/message-history/spec.md` | — | `0362135c0a81` |
| `docs/contracts/slice3-message-envelope.md` | 1.3 | `7bd9a65796dc` |
| `docs/contracts/slice3-message-history.md` | 1.1 | `1972058e18d4` |

## Scenario coverage

| Capability / Scenario | Task | Test | Tag |
|-----------------------|------|------|-----|
| `messaging` / Stored message is accepted | Task 2 | `MessageReceiptIntegrationTest.storedMessage_isAccepted` | `spec:messaging/stored-message-is-accepted` |
| `messaging` / Invalid frame is rejected | Task 2 | `MessageReceiptIntegrationTest.invalidFrame_isRejected` | `spec:messaging/invalid-frame-is-rejected` |
| `messaging` / Receipt goes only to the sender | Task 2 | `MessageReceiptIntegrationTest.acceptedMessage_recipientGetsNoReceipt` | `spec:messaging/receipt-goes-only-to-the-sender` |
| `messaging` / Receipt and delivery at the same time | Task 2 | `WebSocketSessionRegistryTest.twoThreadsSending_bothFramesArrive` | `spec:messaging/receipt-and-delivery-at-the-same-time` |
| `messaging` / Message for replaced keys is refused | Task 1 | `OutdatedRecipientKeysIntegrationTest.replacedKey_isRefused_andNothingIsStoredOrPublished` | `spec:messaging/message-for-replaced-keys-is-refused` |
| `messaging` / Message for current keys is accepted | Task 1 | `OutdatedRecipientKeysIntegrationTest.currentKey_isStoredWithTheKey_andPublished` | `spec:messaging/message-for-current-keys-is-accepted` |
| `messaging` / Message naming no key is accepted | Task 1 | `OutdatedRecipientKeysIntegrationTest.noKey_isStored_andPublished` | `spec:messaging/message-naming-no-key-is-accepted` |
| `messaging` / Registration racing a message | Task 1 | `OutdatedRecipientKeysIntegrationTest.registrationDuringRouting_waits_andTheMessageKeepsTheOldKey` | `spec:messaging/registration-racing-a-message` |
| `messaging` / Refused message is sent again | Task 8 | `KeyChangeResendTests.refusedMessage_isSentAgain_andTheContactOpensIt` | `spec:messaging/refused-message-is-sent-again` |
| `messaging` / Refused after leaving the chat | Task 8 | `KeyChangeResendTests.refusedAfterLeaving_isStillSentAgain` | `spec:messaging/refused-after-leaving-the-chat` |
| `messaging` / Several refused messages keep their order | Task 8 | `KeyChangeResendTests.severalRefused_fetchOnce_andKeepTheirOrder` | `spec:messaging/several-refused-messages-keep-their-order` |
| `messaging` / Second refusal fails the message | Task 8 | `KeyChangeResendTests.refusedTwice_fails_andIsNotSentAThirdTime` | `spec:messaging/second-refusal-fails-the-message` |
| `messaging` / Unavailable new keys fail the message | Task 8 | `KeyChangeResendTests.unavailableKeys_failTheMessage` | `spec:messaging/unavailable-new-keys-fail-the-message` |
| `messaging` / Forged new keys are not trusted | Task 5 | `KeyChangeTrustTests.forgedBundle_throws_andKeepsKeyAndSession` | `spec:messaging/forged-new-keys-are-not-trusted` |
| `messaging` / Stored key differs from the session | Task 8 | `KeyChangeResendTests.storedKeyDiffersFromTheSession_isRecovered` | `spec:messaging/stored-key-differs-from-the-session` |
| `messaging` / Message from a reinstalled contact opens | Task 5 | `KeyChangeTrustTests.messageFromReinstalledContact_opens` | `spec:messaging/message-from-a-reinstalled-contact-opens` |
| `messaging` / Reply uses the new session | Task 5 | `KeyChangeTrustTests.replyAfterTheChange_opensForTheContact` | `spec:messaging/reply-uses-the-new-session` |
| `messaging` / Change found when sending shows the notice | Task 9 | `KeyChangeNoticeTests.changeFoundWhenSending_showsTheNotice` | `spec:messaging/change-found-when-sending-shows-the-notice` |
| `messaging` / Change found when receiving shows the notice | Task 9 | `KeyChangeNoticeTests.changeFoundWhenReceiving_showsTheNotice` | `spec:messaging/change-found-when-receiving-shows-the-notice` |
| `messaging` / Notice survives a relaunch | Task 9 | `KeyChangeNoticeTests.reopenedDatabase_keepsTheNoticeInItsPlace` | `spec:messaging/notice-survives-a-relaunch` |
| `messaging` / First keys show no notice | Task 5 | `KeyChangeTrustTests.firstKey_recordsNoChange` | `spec:messaging/first-keys-show-no-notice` |
| `messaging` / One change shows one notice | Task 5 | `KeyChangeTrustTests.lateMessageWithTheOldKey_recordsNoFurtherChange` | `spec:messaging/one-change-shows-one-notice` |
| `messaging` / Envelope round-trips through a frame | existing, Task 4 | `WebSocketEncodingTests.decodeRoundTripsEncodedEnvelope` | `spec:messaging/envelope-round-trips-through-a-frame` |
| `messaging` / Non-envelope text is ignored | existing, Task 4 | `WebSocketEncodingTests.unknownText_decode_throws` | `spec:messaging/non-envelope-text-is-ignored` |
| `messaging` / Envelope names the recipient's key | Task 6 | `ChatConnectionTests.envelope_namesTheKeyItWasMadeFor` | `spec:messaging/envelope-names-the-recipient-s-key` |
| `message-history` / Backlog pages in order | existing | `MessageHistoryControllerIntegrationTest.paginatesBacklogInOrderWithKeysetCursor` | `spec:message-history/backlog-pages-in-order` |
| `message-history` / Unsettled rows are withheld | existing | `MessageHistoryControllerIntegrationTest.withholdsRowsThatHaveNotYetSettled` | `spec:message-history/unsettled-rows-are-withheld` |
| `message-history` / Tied rows are returned once | existing | `MessageHistoryControllerIntegrationTest.keysetPredicateReturnsBothTiedRowsExactlyOnceWhenPagingAcrossTheTie` | `spec:message-history/tied-rows-are-returned-once` |
| `message-history` / Only the caller's messages are returned | existing | `MessageHistoryControllerIntegrationTest.returnsOnlyMessagesAddressedToCaller` | `spec:message-history/only-the-caller-s-messages-are-returned` |
| `message-history` / Malformed cursor is rejected | existing | `MessageHistoryControllerIntegrationTest.malformedCursor_returns400` | `spec:message-history/malformed-cursor-is-rejected` |
| `message-history` / Page size is capped | existing | `FetchMessageHistoryUseCaseTest.overMaxLimit_isCappedAt200` | `spec:message-history/page-size-is-capped` |
| `message-history` / Messages for replaced keys are left out | Task 3 | `EarlierKeysBacklogIntegrationTest.messagesForReplacedKeys_areLeftOut_andReported` | `spec:message-history/messages-for-replaced-keys-are-left-out` |
| `message-history` / No earlier messages are reported without a key change | Task 3 | `EarlierKeysBacklogIntegrationTest.unchangedKeys_reportNone` | `spec:message-history/no-earlier-messages-are-reported-without-a-key-change` |
| `message-history` / Backlog is decrypted, persisted and the cursor advanced | existing | `BacklogSyncTests.decryptsPersistsAndAdvancesCursor` | `spec:message-history/backlog-is-decrypted-persisted-and-the-cursor-advanced` |
| `message-history` / Stored message is not decrypted again | existing, Task 4 | `BacklogSyncTests.skipsAlreadyStoredMessageWithoutDecryptingAndStillAdvances`, `BacklogSyncTests.liveMessageServedAgainInLowercase_isNotDecryptedAgain` | `spec:message-history/stored-message-is-not-decrypted-again` |
| `message-history` / Undecryptable message is skipped | existing | `BacklogSyncTests.skipsAnUndecryptableMessageAndKeepsGoing` | `spec:message-history/undecryptable-message-is-skipped` |
| `message-history` / Persist failure stops sync | existing | `BacklogSyncTests.stopsAndDoesNotAdvanceWhenPersistingFails` | `spec:message-history/persist-failure-stops-sync` |
| `message-history` / User is told how many were skipped | existing | `ConversationListViewModelTests.refreshTellsTheUserHowManyMessagesWereSkipped` | `spec:message-history/user-is-told-how-many-were-skipped` |
| `message-history` / Earlier messages are explained once | Task 9 | `ConversationListViewModelTests.earlierMessages_areExplainedOnce` | `spec:message-history/earlier-messages-are-explained-once` |
| `message-history` / Thread is restored from the store | existing | `ChatThreadViewModelPersistenceTests.loadsExistingThreadFromRepositoryOnLoad` | `spec:message-history/thread-is-restored-from-the-store` |
| `message-history` / Thread is ordered by send time | existing | `GRDBMessageRepositoryTests.savesAndLoadsThreadInSentAtOrder` | `spec:message-history/thread-is-ordered-by-send-time` |
| `message-history` / Late arrival slots into place | existing | `ChatThreadViewModelPersistenceTests.lateArrivalInsertsInSentAtOrderNotAppended` | `spec:message-history/late-arrival-slots-into-place` |
| `message-history` / Failed send is marked failed | existing | `ChatThreadViewModelPersistenceTests.sendMarksFailedInBothUiAndRepositoryWhenTransportFails` | `spec:message-history/failed-send-is-marked-failed` |
| `message-history` / Interrupted sends are failed on relaunch | existing | `GRDBMessageRepositoryTests.failInterruptedSendsMarksOnlySendingRowsFailed` | `spec:message-history/interrupted-sends-are-failed-on-relaunch` |
| `message-history` / Accepted message is marked sent | Task 7 | `MessageReceiptTests.accepted_marksSent_onScreenAndInTheStore` | `spec:message-history/accepted-message-is-marked-sent` |
| `message-history` / Rejected message is marked failed | Task 7 | `MessageReceiptTests.rejected_marksFailed` | `spec:message-history/rejected-message-is-marked-failed` |
| `message-history` / Missing receipt fails the message | Task 7 | `MessageReceiptTests.noReceiptIn10Seconds_orLostConnection_marksFailed` | `spec:message-history/missing-receipt-fails-the-message` |
| `message-history` / Leaving the chat does not fail a message | Task 7 | `MessageReceiptTests.leavingTheChat_keepsWaitingForTheReceipt` | `spec:message-history/leaving-the-chat-does-not-fail-a-message` |
| `message-history` / Late refusal leaves the message failed | Task 8 | `KeyChangeResendTests.lateRefusal_staysFailed_andIsNotSentAgain` | `spec:message-history/late-refusal-leaves-the-message-failed` |
| `message-history` / Late acceptance corrects a failed message | Task 7 | `LateReceiptTests.lateAcceptance_turnsFailedIntoSent` | `spec:message-history/late-acceptance-corrects-a-failed-message` |

## Global Constraints

- Exact text (design, Locked decisions):
  - notice in the chat: "This person's security keys changed. They may have a new iPhone or have reinstalled Cloak. Messages they hadn't received won't arrive."
  - conversation list, after a reinstall: "Messages from before you signed in on this iPhone can't be shown here."
- A receipt is awaited for 10 s from the moment the frame is written; a message sent again gets a new 10 s.
- One key fetch and one resend per message, with the same `messageId`. Never a third send.
- "accepted" is sent after the message is stored and before Kafka is called.
- `toIdentityKey` is base64 of 33 bytes, optional; absent means accepted unchecked and stored with no key.
- No key, `sub`, ciphertext or message text in a log, metric, trace or error. Message ids and case names only.
- Frames that close the connection today (unreadable JSON, ciphertext that is not base64, an id that is not a UUID)
  still do. Only `InvalidFrameException` becomes "rejected".
- New user-facing text is `LocalizedStringResource`; view models that hold `String` today keep it.
- Scenario tests use Cloak's `@Test("spec:<capability>/<slug>")` form in Swift and `@Tag("spec:…")` in Java.
- App work: new files need `xcodegen generate -q && pod install` in `app/`; check `pgrep -x Xcode` first and stop if Xcode
  is open. Run tests on the simulator "iPhone 17e" only and shut it down afterwards. Targeted run:
  `xcodebuild test -workspace Cloak.xcworkspace -scheme Cloak -destination 'platform=iOS Simulator,name=iPhone 17e' -derivedDataPath build/derived -only-testing:CloakTests/<Suite> -quiet`
- Run the server and app checks at the same time when both are needed; never two `xcodebuild` or two Gradle runs at once.
- Feature never imports another Feature; Foundation holds no Feature types. No libsignal type leaves `Foundation/Encryption`.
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
- iOS rules digest (`.claude/rules/app/ios.md`), verbatim:
  - Layers are compiled: App → Feature → Data → Foundation, with `<App>UI` at Foundation level; no feature imports
    another feature or a Foundation package other than `<App>UI`. `scripts/check-layers` fails a wrong-way dependency.
  - Packages are named `<App><Layer><Feature>`; a type's suffix (`View`, `ViewModel`, `Route`, `Router`, `Repository`,
    `Client`, `Transport`, `Sync`, `Store`, `Mapper`, `DisplayModel`) names its file; fakes are `Fake…`.
  - Swift 6, complete concurrency checking: actors own stateful infrastructure; UI types are `@MainActor`, written
    explicitly; one serial path per stateful SDK; no `@unchecked Sendable` without a comment naming the invariant.
  - Constructor injection from one composition root; no singletons, `.shared`, `@Environment` DI or `try!` at startup.
  - Dumb views; `@MainActor @Observable` view models (never `ObservableObject`); display mappers; `NavigationStack` with
    enum routes; previews from fakes.
  - One `Client` per API with timeouts; the `{data, errors, traceId}` envelope decoded once in Foundation; tolerant
    decoding; retries only for idempotent calls; idempotency keys on writes; `X-App-Version` on every request.
  - Labels, Dynamic Type and contrast from the first screen; String Catalogs; `performAccessibilityAudit` in UI tests.
  - `os.Logger` with privacy: ids only, the server `traceId` on failures; never `print()`.
  - Swift Testing on fakes, no backend; in-memory GRDB; contract fixtures; XCUITest for flows; coverage ≥ 90%; tests
    proving a scenario carry `spec:<capability>/<scenario-slug>`.
  - Run `./scripts/coverage.sh` in `app/` before reporting done.

## Review Focus

1. A message is answered while the user is opening the same chat again: its bubble must show the result, not stay
   "Sending…". Task 7: `chatOpenedAgainWhileWaiting_showsTheResult`.
2. Keys change twice while one chat is open: the second change must also be fetched and sent again. Task 8:
   `secondKeyChangeLater_isHandledToo`.
3. The user types while new keys are being fetched: the new message goes out after the refused ones. Task 8:
   `messageTypedDuringTheFetch_goesOutLast`.
4. Both people reinstall: each side must open the other's next message. Task 5: `bothReinstalled_canStillTalk`.
5. A receipt for an unknown message id, or the same receipt twice, changes nothing. Task 7:
   `unknownOrRepeatedReceipt_changesNothing`.

## Living-plan log

| Date | Type | Note |
|------|------|------|
| 2026-12-25 | API fact | The app sends `UUID().uuidString` (capitals); live delivery repeats it, but `GET /v1/messages` returns Postgres's lower case, and the app's `contains(messageId:)` is case-sensitive. A message received live should therefore be decrypted again by the next sync and counted as "couldn't be opened". From reading the code; Task 4's first test proves it. |
| 2026-12-25 | ruling | The key check is validated in its own V9 and Task 3's index is V10 — one Flyway file is one transaction, so validating in V8 gave no lock benefit. |
| 2026-12-25 | ruling | `MessagePublishIntegrationTest` was fixed in Task 1, outside its file list: it failed when another test's record came first on the shared topic, and Task 1 adds such records. Test-only. |
| 2026-12-25 | spec change | Design 1.1 and `messaging`: new scenario "Stored key differs from the session". A tampered or half-saved incoming message can leave the two apart; the app then recovers as after a refusal, within the same limits. |
| 2026-12-25 | ruling | A refusal naming a key the app has already replaced is sent again without a fetch, because each fetch uses up a one-time prekey. |
| 2026-12-25 | ruling | Ruling: 1 — when a refusal arrives and the stored key already differs from the one the message named (the contact wrote first), T8 sends again without a fetch — each fetch uses up a one-time prekey — costs one extra refusal if that key is also old. |
| 2026-12-25 | ruling | Ruling: 2 — targeted suites while iterating, whole component suite once per task before its commit — costs nothing. |
| 2026-12-25 | ruling | Ruling: 3 — the checkpoint note says 51 scenarios; it is 49. Corrected in the next checkpoint. |
| 2026-12-25 | ruling | Ruling: 4 — VALIDATE moves out of V8 into its own V9, and Task 3's index becomes V10 — one Flyway file is one transaction, so NOT VALID gave no benefit, and the Postgres rule and V5/V6 split them — costs one more small file. |
| 2026-12-25 | ruling | Ruling: 5 — MessagePublishIntegrationTest is fixed in Task 1 though outside its file list — Task 1's tests add records to the shared topic and make the known flake likelier — test-only change. |
| 2026-12-25 | ruling | Ruling: 6 — the two test names Checkstyle refused stay renamed — neither is in the coverage table — no cost. |
| 2026-12-25 | ruling | Ruling: 7 — Task 1's four Minors were sent with round 1, though the fix loop says Minors are deferred — already dispatched, all in the same two files, and Task 2 changes the same path — costs a slightly larger re-review. From Task 2 on, Minors are deferred to the ledger. |
| 2026-12-25 | ruling | Ruling: 8 — a session over its send limit is closed with the exception's status, not just skipped — Spring's wrapper ignores later sends silently after that, which would lose messages; closing makes the app reconnect and fetch its backlog — costs one reconnect. |
| 2026-12-25 | ruling | Ruling: 9 — a rejected frame with no messageId gets no receipt, only a log line — there is nothing to match it to — no cost. |
| 2026-12-25 | ruling | Ruling: 10 — Task 2 also stops the consumer logging the recipient's sub on a failed delivery — older line, but the constraint forbids it and the task changes that code. |
| 2026-12-25 | deferred | minor (deferred): Task 2: a failed flush can be logged against the wrong message and B's buffered frame is lost unlogged; close the session on any send failure (changes sessionClosingAsItIsSentTo_…) **Done in the tidy-up.** |
| 2026-12-25 | deferred | minor (deferred): Task 2: rejected frames put unvalidated messageId text into log lines (forgeable line breaks); log it only if it parses as a UUID **Done in the tidy-up.** |
| 2026-12-25 | deferred | minor (deferred): Task 2: server/README.md should say a slow session is closed when the next frame is sent to it **Done in the tidy-up.** |
| 2026-12-25 | deferred | minor (deferred): Task 2: send/close/log policy could leave WebSocketSessionRegistry for its own class **Done in the tidy-up.** |
| 2026-12-25 | deferred | minor (deferred): Task 2: the concurrency scenario test should send through the production send, and the 10 s / 512 KiB limits need an assertion **Done in the tidy-up.** |
| 2026-12-25 | ruling | Ruling: 11 — the first two deferred points above are fixed in the tidy-up wave before definition-of-done, not left for later — one can lose a delivery until the next sync, the other touches log safety — costs one small server round. |
| 2026-12-25 | ruling | Ruling: 12 — an otherwise valid frame with no messageId still closes the connection, as before this change; "log line only" covers frames already rejected for another reason — it is one of the unreadable frames — no cost. |
| 2026-12-25 | deferred | minor (deferred): Task 3: db/README.md's V10 recovery steps need `flyway repair` between the drop and the re-run, and DROP INDEX CONCURRENTLY IF EXISTS (fix in the tidy-up wave) **Done in the tidy-up.** |
| 2026-12-25 | deferred | minor (deferred): Task 3: the flag query visits all of a caller's keyed rows on every page; INCLUDE recipient_device_id or a retention rule later (note for the roadmap) **Open.** |
| 2026-12-25 | ruling | Ruling: 13 — Task 4 adds a case-insensitive, non-unique index on message ids — comparing NOCASE cannot use the primary key's index, so each backlog message would scan the whole table — costs a small index. |
| 2026-12-25 | deferred | minor (deferred): Task 4: no test asserts that idx_message_id_nocase exists **Done in the tidy-up.** |
| 2026-12-25 | deferred | minor (deferred): Task 4: a non-string "type" on an otherwise valid envelope throws; read it leniently **Kept as is, ruling 30.** |
| 2026-12-25 | deferred | minor (deferred): Task 4: the new repository test leaves a temporary file behind (existing pattern) **Done in the tidy-up.** |
| 2026-12-25 | ruling | Ruling: 14 — replaceSession starts from the stored session record, so the old session is archived, not lost — messages already on their way on the old session can still open — no cost. |
| 2026-12-25 | ruling | Ruling: 15 — Task 8 treats a local untrustedIdentity on encrypt like a "keys changed" refusal: one bundle fetch, replaceSession, one try — a tampered or half-saved incoming message can leave the stored key and the session apart, and sending would then fail until the contact writes again. It gives a dishonest server nothing new: it can already answer "keys changed" at any time, and a key not seen before still leaves a notice — costs a design amendment (Trusting a new key), to be made with Task 8 and told to the user. |
| 2026-12-25 | ruling | Ruling: 16 — conditions on ruling 15 for Task 8: local recovery counts against the same one-fetch-per-message limit, and it also covers establishOutbound refusing a changed key (ensureSession), not only encrypt — otherwise swapped keys could cause repeated fetches, or every send could stay stuck. |
| 2026-12-25 | deferred | minor (deferred): Task 5: ENCRYPTION.md §6.5 must say a repeated pre-key message's key is not authenticated; the swapped-key probe becomes a permanent test ending in replaceSession restoring sending **Done in Task 8.** |
| 2026-12-25 | ruling | Ruling: 17 — a message still waiting for the connection when the user leaves is finished, not failed at once; the older tests that pin failing it change — the new spec says leaving does not fail a message — no cost. |
| 2026-12-25 | ruling | Ruling: 18 — a chat that was left while connecting and whose sign-in ends has its waiting messages marked failed — nothing is lost and the user can see it; a general retry is Feature 4 — costs sending that message again. |
| 2026-12-25 | ruling | Ruling: 19 — session set-up moves to its own file as part of that fix (Minor 1) — the fix needs a home for "stop waiting", and Task 8 adds to the same code — no cost. |
| 2026-12-25 | deferred | minor (deferred): Task 6: onEnd should be passed in init, not a settable var **Done in the tidy-up.** |
| 2026-12-25 | deferred | minor (deferred): Task 6: no test leaves the chat during the renewal after a 401 **Done in the tidy-up.** |
| 2026-12-25 | ruling | Ruling: 20 — SendQueue keeps a message sent after the connection ended behind an abandoned one until its token renewal ends (found in re-review, older than the fix) — fixed in Task 7, which works on the same path — costs one test and a small change. |
| 2026-12-25 | ruling | Ruling: 21 — background time is held while any message is unfinished, chat open or left — the spec says "leaves the chat or the app" — no cost. |
| 2026-12-25 | ruling | Ruling: 22 — "accepted" after "rejected" for one message shows it as sent — accepted means the server stored it, which is the truth the status reports; the server sends one receipt per frame, so it should not occur — no cost. |
| 2026-12-25 | deferred | minor (deferred): Task 7: "Send failed" is logged even when the message already has its result **Done in the tidy-up.** |
| 2026-12-25 | deferred | minor (deferred): Task 7: no test for accepted-then-the-write-throws **Done in the tidy-up.** |
| 2026-12-25 | deferred | minor (deferred): Task 7: the background-time test would pass without waiting for the disconnect **Done in the tidy-up.** |
| 2026-12-25 | deferred | minor (deferred): Task 7: ReceiptTracker keeps every failed message's id until the connection ends (small; needed for late acceptance) **Open.** |
| 2026-12-25 | deferred | minor (deferred): Task 7: ChatConnection.swift is 320 lines; move the unfinished-message bookkeeping out when Task 8 adds to it **Done in Task 8.** |
| 2026-12-25 | deferred | minor (deferred): Task 7: connectionFailsAfterLeaving_failsTheWaitingMessages' "nothing sent" check always holds (older than Task 7) **Done in the tidy-up.** |
| 2026-12-25 | ruling | Ruling: 23 — a bundle fetched for first set-up whose key differs from the stored one is used for replaceSession directly — it was just fetched, and a second fetch would use another one-time prekey; it counts as that message's one fetch. |
| 2026-12-25 | ruling | Ruling: 24 — the late old-key message during a round stays as it is: the message fails visibly and the next one recovers; it is documented in design.md's error table and pinned by a test in the tidy-up wave — replaying the bundle could reuse a one-time prekey — costs one rare resend by hand. |
| 2026-12-25 | ruling | Ruling: 25 — into the tidy-up wave, not deferred further: an explicit timeout on the key fetch (it now holds newer messages back; project rule), a drop during and after a resend's write, a held message refused with others behind it, and seeing swappedKeyWhileWaitingForTheRefusal_isRecovered fail. |
| 2026-12-25 | ruling | Ruling: 26 — whether an install has been told is decided when its table is first created (an existing cursor then means an update), not by looking at the cursor later — a first sync that stops part-way also leaves a cursor, and the line would then never show — no cost. |
| 2026-12-25 | ruling | Ruling: 27 — the first sync that reaches the end settles the question either way: with nothing to explain, the line never shows on that install — the spec says "the first completed sync" — no cost. |
| 2026-12-25 | ruling | Ruling: 28 — a non-UUID message id that passes validation still closes the connection, as before this change; Spring then logs an exception quoting at most 36 characters the sender chose — not a secret or another user's data, and the close is existing behaviour — costs a possible odd log line. |
| 2026-12-25 | deferred | minor (deferred): Spring's log of a non-UUID message id can hold a line break (pre-existing; ruling 28) **Done, ruling 29.** |
| 2026-12-25 | ruling | Ruling: 29 — its Minors are fixed in one short server round after the app round (resume a90486628bfc98bef), since READMEs cannot change after the final review; this replaces ruling 28: the non-UUID exception no longer quotes the id, and the connection still closes — cheap, and the README then tells the truth — no cost. |
| 2026-12-25 | ruling | Ruling: 30 — a frame whose type is present but not a string stays logged and ignored — the contract gives delivery frames no type, and the message is stored, so the backlog brings it — costs a later delivery if a server ever sent one. |
| 2026-12-25 | ruling | Ruling: 31 — the 10 s key-fetch limit is an idle limit, not a total one — a server that trickles its answer can also refuse or stall messages in other ways — costs a longer "Sending…" with such a server. |
| 2026-12-25 | ruling | Ruling: 32 — this tidy-up round's Minors go with the fix round, against the fix-loop's usual rule — this wave is itself the last place for Minors, and tests and READMEs are frozen after the final review — costs a slightly larger re-review. |
| 2026-12-25 | deferred | minor (deferred): Tidy-up app: no unit test of WebSocketMessageTransport reading on after an undecodable frame **Open.** |
| 2026-12-25 | ruling | Ruling: 33 — an unreadable frame's parse error quotes client text (up to the whole frame: subs, ciphertext, key; never plaintext) in Spring's log, and by inference in the trace; older than this branch, but fixed here: the constraint forbids it and this change writes the logging rule down — a few lines in the handler — no cost. |
| 2026-12-25 | deferred | minor (deferred): Tidy-up server: the unreadable-frame unit test asserts no cause but not "no suppressed exceptions"; README says "unreadable JSON" where "a frame that cannot be parsed" is more exact **Open.** |
| 2026-12-25 | deferred | minor (deferred): Tidy-up app: the screen tests limit readings, not time, so on a machine over 6x slower a missing text ends as a time limit; not run at 375 pt **Open.** |
| 2026-12-25 | spec change | Design 1.2: the error table names the rare case where a late message made with old keys fails the message being sent again (ruling 24). No scenario changed. |
| 2026-12-25 | added work | A tidy-up round after Task 9, server and app, for the reviews' deferred points. |
| 2026-12-25 | acceptance | On 7b2bf7d: real server, Keycloak, Kafka, throwaway database, two new simulators, two new users. Pass: chat both ways; send and leave; relaunch; reinstalls on each side with either writing first, chat open or app closed; the earlier-messages line once; server frozen (failed after 9.9 to 10.4 s) and stopped; no key, `sub`, ciphertext or text in either app log or the server log; both texts in light, dark and large type. No message lost, repeated or out of order. |
| 2026-12-25 | acceptance | Found: after a refusal, the chat did not scroll to the new notice in 2 of 6 tries (long chat, keyboard open). Fixed before the final review. |
| 2026-12-25 | ruling | Ruling: 34 — the scroll fix (79ad138) is not tested on iOS 17: no iOS 17 simulator is installed, and a miss there only leaves a notice to be scrolled to — listed for a check before release. |
| 2026-12-25 | deferred | minor (deferred): scroll fix: run `ChatScrollTests` on iOS 17 and with a 400 ms main-thread stall; the comment should say the completion comes after a parallel animation; no case guarantees a row added during a queued scroll. **Open.** |
| 2026-12-25 | measurement | From the final Postgres review (300,000 messages, 50,000 devices, local): the earlier-keys query takes 0.09 ms through V10 for a user with 40 messages, and about 89 ms with a full scan for one with 100,000 messages and no key change. Retention (H3) bounds it. |
| 2026-12-25 | review | Final review, round 1 at 23e4847: code, Spring Boot, Postgres, iOS, Kafka and OTel approve; spec asks for the user's answer on design 1.1. Fixed in round 1: the lost "Reopen the conversation" advice, the port's name (`DeviceIdentityQueryPort` is now `RecipientKeyLockPort`), a log line and dashboard series for refusals, Kafka's block limit below the receipt wait, `TracingIntegrationTest` finding its own trace, contract wording, the split fixture. |
| 2026-12-25 | deferred | minor (deferred): counters for rejected frames and closed sessions (R3); a repeated `messageId` overwrites a stored message (older; H1); a failed last message is not marked on the list, and a frame left for the next sync does not ask for one (Feature 4). **Open, on the roadmap or R3.** |
| 2026-12-26 | decision | The user approved design amendment 1.1 (the app also accepts a contact's new keys when it finds the mismatch itself) and the edits to `db/CLAUDE.md` and `obs/CLAUDE.md`. Design 1.3 records it. |
| 2026-12-26 | review | Fix round 1: `0a29351` (app, 538 tests, 97.2% coverage), `cca24cb` (server and obs, 135 unit and 125 integration tests). |
| 2026-12-26 | deferred | minor (deferred): metric series carry no instance label, so two server instances would overwrite each other in Prometheus (R3). The dashboard's refused series was not viewed in Grafana. **Open.** |
| 2026-12-26 | review | Final review, round 2 at 1e02aad: spec, Spring Boot, Postgres, iOS and Kafka approve; OTel asks that `TelemetryPrivacyIntegrationTest` check its own message's trace and logs, not the first it finds (older gap). Fixed in round 2, with the last mentions of Kafka's old 10 s limit. |
| 2026-12-26 | finding | Fix round 2, `f885b22` (server tests only; 135 unit, 125 integration). The privacy test's log check had been empty in the full suite: every new Spring context takes over the log export, so no server line reached Loki during it. It now starts its own context, waits for its own marker line, and checks the ciphertext, the recipient's key and both `sub`s in its own trace and in all log lines. Seven deliberate leaks each made it fail; no real leak found. The two other tests that read Loki check that a line is there, so they cannot pass empty. |
| 2026-12-26 | deferred | minor (deferred): no ArchUnit rule stops a command from using a query port; the rule first needs the fetch use cases moved to `usecase/query/`. **Open.** |
| 2026-12-26 | review | Final review, round 3 at d75ea91: all seven reviewers approve; 260 server tests green on two clean exports. |
| 2026-12-26 | deferred | minor (deferred): `obs/CLAUDE.md` lets a `sub` be a trace or log attribute, while the privacy test forbids it for messages (R3); a comment in `OutboundMessageConsumerTest` gives the wrong reason for leaving the key out (the contract does, it is not a secret from the recipient). **Open.** |
| 2026-12-25 | acceptance | Seen and allowed by the design: a message sent while the server was frozen arrives although it shows as failed, and stays failed if the sender has left the chat. |
| 2026-12-25 | acceptance | Not run: several messages refused together (the test types too slowly; covered by automated tests), VoiceOver, a real iPhone, messages stored before V8, iOS stopping the app while a message waits. |

---

### Task 1: The server refuses messages for replaced keys

**Agent:** `keel-spring-boot:implementer` · **Skills:** `keel-postgres:migrations`, `keel-postgres:schema-and-data`,
`keel-spring-boot:persistence`, `keel-spring-boot:use-cases-and-adapters`, `keel-spring-boot:testing`

**Files:**
- Create: `db/migrations/V8__add_message_recipient_identity_key.sql`, `V9__validate_message_recipient_identity_key.sql`,
  `server/src/integrationTest/java/com/cloak/server/OutdatedRecipientKeysIntegrationTest.java`,
  `usecase/RouteOutcome.java`, `usecase/RouteReceipt.java`, `port/output/device/DeviceIdentityQueryPort.java` and its
  adapter in `adapter/output/database/device/`
- Modify: `usecase/{RouteMessageUseCase,RouteMessageCommand}.java`, `domain/message/Message.java`,
  `adapter/output/database/message/{EncryptedMessageEntity,MessageRowMapper}.java`,
  `adapter/input/websocket/{InboundEnvelope,MessageWebSocketHandler}.java`, `db/README.md`, and callers in tests

**Interfaces:**
- Produces:

```java
public enum RouteOutcome { ACCEPTED, RECIPIENT_KEYS_CHANGED }
@FunctionalInterface public interface RouteReceipt { void send(RouteOutcome outcome); }
void RouteMessageUseCase.route(RouteMessageCommand cmd, RouteReceipt receipt)   // receipt called exactly once
record RouteMessageCommand(…existing…, byte[] recipientIdentityKey)            // last; nullable
/** Locks the device row against a new registration until the caller's transaction ends. */
Optional<byte[]> DeviceIdentityQueryPort.lockIdentityKey(String ownerSub, int deviceNumber)
```

- [ ] **Step 1:** Run `keel-specs pins docs/plans/2026-12-24-contact-key-change.md`. Expected: exit 0.
- [ ] **Step 2: Write the failing tests** in `OutdatedRecipientKeysIntegrationTest` (extends `IntegrationTestBase`; registers
  devices through `DeviceKeyRepositoryPort`).

```java
void replacedKey_isRefused_andNothingIsStoredOrPublished()   // outcome RECIPIENT_KEYS_CHANGED; find(id) empty; no Kafka record with the id
void currentKey_isStoredWithTheKey_andPublished()            // ACCEPTED; column equals the key
void noKey_isStored_andPublished()                           // ACCEPTED; column is null, though the recipient re-registered
void recipientWithoutDevice_andAKey_isRefused()
void registrationDuringRouting_waits_andTheMessageKeepsTheOldKey()
  // hold the routing transaction open after lockIdentityKey; upsert on another thread does not finish until it commits
void receipt_isSentBeforePublishing_andAFailingReceiptDoesNotStopIt()   // unit test with fakes: order store, receipt, publish
void wrongLengthKey_throwsInvalidFrame()                     // 32 and 34 bytes
```

- [ ] **Step 3:** In `server/`: `./gradlew integrationTest --tests "*OutdatedRecipientKeys*"`. Expected: does not compile.
- [ ] **Step 4: Implement.** V8 adds `recipient_identity_key BYTEA` with a `NOT VALID` check
  `octet_length(recipient_identity_key) = 33`; V9 validates it. `lockIdentityKey` is `SELECT public_key … FOR SHARE`, called inside the
  existing `tx` before `save`, only when the command has a key. Refused messages count in `cloak.messages.refused`. The
  handler decodes `toIdentityKey` (bad base64 is an `InvalidFrameException`) and passes a no-op receipt for now.
- [ ] **Step 5:** Run the class again, then `./gradlew check`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(server): refuse messages for keys the recipient has replaced`.

### Task 2: The server answers each message with a receipt

**Agent:** `keel-spring-boot:implementer` · **Skills:** `keel-spring-boot:use-cases-and-adapters`,
`keel-spring-boot:resilience`, `keel-spring-boot:observability`, `keel-spring-boot:testing`

**Files:**
- Create: `adapter/input/websocket/ReceiptFrame.java`,
  `server/src/integrationTest/java/com/cloak/server/MessageReceiptIntegrationTest.java`,
  `docs/contracts/fixtures/slice3-message-receipt.json`
- Modify: `adapter/input/websocket/{WebSocketSessionRegistry,MessageWebSocketHandler}.java`,
  `adapter/input/kafka/OutboundMessageConsumer.java`, their unit tests, `docs/contracts/fixtures/slice3-message-envelope.json`
  (add `toIdentityKey`), `server/README.md`

**Interfaces:**
- Consumes: `route(cmd, receipt)`, `RouteOutcome`.
- Produces: `record ReceiptFrame(String type, String messageId, String outcome)`; outcomes `accepted`,
  `recipientKeysChanged`, `rejected`; `messageId` is repeated exactly as received.
  `WebSocketSession WebSocketSessionRegistry.add(String sub, WebSocketSession session)` returns the wrapped session;
  `Optional<WebSocketSession> find(String sub, String sessionId)`; `remove` works by session id.

- [ ] **Step 1:** Pins, as in Task 1.
- [ ] **Step 2: Write the failing tests.**

```java
// MessageReceiptIntegrationTest: real sockets, tokens for alice and bob
void storedMessage_isAccepted()                      // equals the fixture's shape; find(id) present when it arrives
void invalidFrame_isRejected()                       // wrong conversationId
void replacedKey_isAnsweredRecipientKeysChanged()
void acceptedMessage_recipientGetsNoReceipt()        // bob gets one frame, with no "type"
// WebSocketSessionRegistryTest: a session that fails when two threads send at once, as Tomcat's does
void twoThreadsSending_bothFramesArrive()
void removedByOriginalSession_isGone()
// OutboundMessageConsumerTest
void sessionOverItsSendLimit_isSkipped_andTheOthersStillReceive()   // SessionLimitExceededException
// MessageWebSocketHandlerTest
void failingReceipt_isLoggedByKind_andDoesNotThrow()
```

- [ ] **Step 3:** `./gradlew test integrationTest --tests "*Receipt*" --tests "*SessionRegistry*"`. Expected: FAIL.
- [ ] **Step 4: Implement** with Spring's `ConcurrentWebSocketSessionDecorator` (send limit 10 s, buffer 512 KiB), created
  in `add`. The handler sends receipts, and the consumer deliveries, only through registered sessions.
- [ ] **Step 5:** `./gradlew check integrationTest`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(server): answer every message with a receipt`.

### Task 3: The backlog leaves out messages for earlier keys

**Agent:** `keel-spring-boot:implementer` · **Skills:** `keel-postgres:migrations`, `keel-spring-boot:persistence`,
`keel-spring-boot:api-and-errors`, `keel-spring-boot:testing`

**Files:**
- Create: `db/migrations/V10__index_message_recipient_identity_key.sql`,
  `server/src/integrationTest/java/com/cloak/server/adapter/input/rest/messages/EarlierKeysBacklogIntegrationTest.java`
- Modify: `port/output/message/MessageHistoryQueryPort.java`, `usecase/FetchMessageHistoryUseCase.java`,
  `adapter/output/database/message/{MessageHistoryQueries,MessageHistoryQueryAdapter}.java`,
  `adapter/input/rest/messages/MessageHistoryResponse.java`, `docs/contracts/fixtures/slice3-message-history.json`

**Interfaces:**
- Produces: `boolean MessageHistoryQueryPort.hasMessagesForEarlierKeys(String recipientSub)`;
  `Page(rows, hasMore, hasMessagesForEarlierKeys)`; JSON field `hasMessagesForEarlierKeys`.

- [ ] **Step 1:** Pins, as in Task 1.
- [ ] **Step 2: Write the failing tests.**

```java
void messagesForReplacedKeys_areLeftOut_andReported()   // old-key, new-key and no-key rows: the last two come back; flag true
void unchangedKeys_reportNone()                         // flag false
void flag_isTrueOnEveryPage_whateverTheCursor()
void pagesStayFull_whenEarlierRowsLieBetweenThem()      // the filter is in the SQL, not applied after the limit
```

- [ ] **Step 3:** `./gradlew integrationTest --tests "*EarlierKeysBacklog*"`. Expected: FAIL.
- [ ] **Step 4: Implement.** Compare with the `public_key` of the caller's device whose number is `recipient_device_id`. V10
  indexes `(recipient_sub, recipient_identity_key)` where the key is not null, because the flag is read with every page;
  confirm with `EXPLAIN` that it is used, and create it as `keel-postgres:migrations` says for a table with rows.
- [ ] **Step 5:** `./gradlew check integrationTest`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(server): leave messages for replaced keys out of the backlog`.

### Task 4: The app reads receipts and compares message ids in one form

**Agent:** `keel-ios:implementer` · **Skills:** `keel-ios:api-and-errors`, `keel-ios:data-and-sync`, `keel-ios:testing`

**Files:**
- Create: `app/Cloak/Foundation/Network/InboundFrame.swift`, `app/CloakTests/InboundFrameTests.swift`
- Modify: `Foundation/Network/{MessageTransport,WebSocketMessageTransport}.swift`,
  `Feature/Conversation/{ChatThreadViewModel,MessageHistoryClient}.swift`,
  `Foundation/Persistence/GRDBMessageRepository.swift`, tests and fakes that build envelopes or streams

**Interfaces:**
- Produces:

```swift
enum MessageReceipt.Outcome: Equatable, Sendable { case accepted, recipientKeysChanged, rejected }   // unknown → .rejected
struct MessageReceipt: Equatable, Sendable { let messageId: String; let outcome: Outcome }
enum InboundFrame: Equatable, Sendable { case message(MessageEnvelope), receipt(MessageReceipt)
    static func decode(text: String) throws -> InboundFrame }
func MessageTransport.inbound() async -> AsyncThrowingStream<InboundFrame, Error>
MessageEnvelope.toIdentityKey: String?          // last init parameter, default nil; left out of the JSON when nil
BacklogPage.hasMessagesForEarlierKeys: Bool     // false when missing
```

- [ ] **Step 1:** Pins, as in Task 1.
- [ ] **Step 2: Write the failing tests.**

```swift
func liveMessageServedAgainInLowercase_isNotDecryptedAgain()   // BacklogSyncTests: stored under a capital id, page has it in lower case; no decrypt, .completed
func newMessage_hasALowercaseId()
func receiptFixture_decodes(); func unknownOutcome_isRejected()
func unknownText_decode_throws()                               // renames nonEnvelopeText_decode_throwsADecodingError, keeps its tag
func historyWithoutTheEarlierKeysField_readsFalse()
```

- [ ] **Step 3:** Run `-only-testing:CloakTests/BacklogSyncTests`. Expected: the first test FAILS, counting 1 skipped. If it
  passes, the logged bug is not real: say so in the report and leave the ids alone.
- [ ] **Step 4: Implement.** New ids are `UUID().uuidString.lowercased()`; `contains` and `updateStatus` compare
  `COLLATE NOCASE`, and `save` skips an id already stored in the other case. The view model ignores receipts until Task 7.
- [ ] **Step 5:** Run every suite touched, then the whole `CloakTests` target. Expected: PASS. `swiftlint lint --strict`: clean.
- [ ] **Step 6: Commit** `feat(app): read receipts, and recognise a message id in either case`.

### Task 5: The app accepts a contact's new keys and records the change

**Agent:** `keel-ios:implementer` · **Skills:** `keel-ios:auth-and-security`, `keel-ios:data-and-sync`, `keel-ios:testing`

**Files:**
- Create: `app/Cloak/Foundation/Encryption/KeyChangeLog.swift`, `app/CloakTests/KeyChangeTrustTests.swift`
- Modify: `Foundation/Encryption/{SignalKeyStore,SessionEstablisher,MessageCrypto}.swift`, `docs/ENCRYPTION.md` (identity
  trust, `peer_identity` row), fakes of the changed protocols

**Interfaces:**
- Produces:

```swift
struct KeyChange: Equatable, Sendable { let id: String; let peerSub: String; let noticedAt: Date }
protocol KeyChangeReading: Sendable { func changes(peerSub: String) throws -> [KeyChange] }   // SignalKeyStore conforms; oldest first
/// Starts a new session with a contact whose keys changed, accepting the bundle's identity key.
func SessionEstablishing.replaceSession(with bundle: RemotePreKeyBundle, recipientSub: String) throws
EncryptedPayload.recipientIdentityKey: Data    // 33 bytes, read in the same exclusive operation as the encryption
```

- [ ] **Step 1:** Pins, as in Task 1.
- [ ] **Step 2: Write the failing tests**, with real libsignal stores for Alice and Bob; "reinstalled" is a new store for Bob.

```swift
func messageFromReinstalledContact_opens()
func replyAfterTheChange_opensForTheContact()
func bothReinstalled_canStillTalk()
func replaceSession_afterAChange_encryptsForTheNewKey()        // payload names the new key; Bob opens it
func establishOutbound_withAChangedKey_isStillRefused()        // SignalError.untrustedIdentity: pins what libsignal checks
func forgedBundle_throws_andKeepsKeyAndSession()               // and records no change
func firstKey_recordsNoChange()
func lateMessageWithTheOldKey_recordsNoFurtherChange()         // then, or after replaceSession back to the new key
func existingInstall_countsStoredKeysAsSeen()                  // peer_identity filled before the new tables exist
```

- [ ] **Step 3:** Run the suite. Expected: does not compile.
- [ ] **Step 4: Implement.** `isTrustedIdentity` answers true for `.receiving`; `.sending` still needs the stored key.
  `replaceSession` gives libsignal an in-memory identity and session store that accepts the one key, then writes key,
  session and change in one transaction, so nothing is saved when it throws. Two new tables: keys seen per contact
  (filled from `peer_identity` when created) and key changes. `saveIdentity` adds a change, in its own transaction, only
  when it replaces a stored key with one never seen for that contact.
- [ ] **Step 5:** Run the suite with `SignalKeyStoreTests`, `SessionEstablisherTests`, `MessageCryptoTests`. Expected: PASS.
- [ ] **Step 6: Commit** `feat(app): accept a contact's new keys and record the change`.

### Task 6: A chat's connection becomes its own component

No change a user can see, except that a message being sent finishes after the chat is left.

**Agent:** `keel-ios:implementer` · **Skills:** `keel-ios:architecture`, `keel-ios:concurrency`,
`keel-ios:sdks-and-lifecycle`, `keel-ios:testing`

**Files:**
- Create: `app/Cloak/Feature/Conversation/{ChatConnection,ChatConnections}.swift`,
  `app/CloakTests/Feature/Conversation/ChatConnectionTests.swift`
- Modify: `Feature/Conversation/ChatThreadViewModel.swift` (keeps bubbles, history, receiving and error text),
  `Feature/Conversations/ConversationListView.swift`, `RootView.swift`, `AppGraph.swift`, chat tests' set-up

**Interfaces:**
- Consumes: Task 4's frames, `EncryptedPayload.recipientIdentityKey`, `BackgroundTime`.
- Produces:

```swift
@MainActor final class ChatConnection {
    /// Status changes and inbound messages go to the open chat; statuses are also stored.
    var onStatus: ((String, MessageStatus) -> Void)?
    var onMessage: ((MessageEnvelope) async -> Void)?
    func run() async throws           // connects and reads until it ends; replaces the view model's start/connect
    func send(_ content: MessageContent, messageId: String) async
    func leave()                      // closes once nothing is waiting
}
/// One per signed-in user, kept in MessagingGraph. Opening a chat again gets the connection still finishing.
@MainActor final class ChatConnections { func connection(for recipient: ResolvedRecipient) -> ChatConnection }
```

- [ ] **Step 1:** Pins, as in Task 1.
- [ ] **Step 2: Write the failing tests.**

```swift
func envelope_namesTheKeyItWasMadeFor()
func leftWhileSending_finishesTheSend_thenDisconnects()
func leftWithNothingWaiting_disconnectsAtOnce()
func openedAgainWhileFinishing_getsTheSameConnection()
func messageArrivingAfterLeaving_isNotDecrypted()     // the next backlog sync collects it
```

- [ ] **Step 3:** Run the suite. Expected: does not compile.
- [ ] **Step 4: Move** connecting, waiting while connecting, session set-up, encrypting and `signedInAgain`'s reconnecting out
  of the view model unchanged. Reading must not depend on the view's task. Work after leaving runs inside
  `BackgroundTime.run`. Existing chat tests keep their assertions; only their set-up may change.
- [ ] **Step 5:** Run the whole `CloakTests` target and SwiftLint. Expected: PASS, clean.
- [ ] **Step 6: Commit** `refactor(app): give a chat's connection its own component`.

### Task 7: "Sent" waits for the receipt

**Agent:** `keel-ios:implementer` · **Skills:** `keel-ios:concurrency`, `keel-ios:api-and-errors`, `keel-ios:testing`

**Files:**
- Create: `app/CloakTests/Feature/Conversation/MessageReceiptTests.swift`
- Modify: `Feature/Conversation/{ChatConnection,ChatThreadViewModel}.swift`; the shared fake transport answers "accepted" by
  default

**Interfaces:**
- Produces: `ChatConnection.init(…, receiptTimeout: Duration = .seconds(10), clock: any Clock<Duration>)`.

- [ ] **Step 1:** Pins, as in Task 1.
- [ ] **Step 2: Write the failing tests** (fake clock, no real waiting).

```swift
func accepted_marksSent_onScreenAndInTheStore()       // "sending" until the receipt
func rejected_marksFailed()
func noReceiptIn10Seconds_orLostConnection_marksFailed()   // two arguments; still sending at 9.9 s
func leavingTheChat_keepsWaitingForTheReceipt()
func lateAcceptance_turnsFailedIntoSent()             // and clears the send error it caused
func chatOpenedAgainWhileWaiting_showsTheResult()
func unknownOrRepeatedReceipt_changesNothing()
func waitingMessage_holdsBackgroundTime_untilAnswered()
```

- [ ] **Step 3:** Run the suite. Expected: FAIL.
- [ ] **Step 4: Implement.** Several messages may wait at once, each with its own deadline from its own write. A refusal
  (`recipientKeysChanged`) marks the message failed until Task 8.
- [ ] **Step 5:** Run the whole `CloakTests` target and SwiftLint. Expected: PASS, clean.
- [ ] **Step 6: Commit** `feat(app): show a message as sent once the server has it`.

### Task 8: Refused messages are sent again with the new keys

**Agent:** `keel-ios:implementer` · **Skills:** `keel-ios:concurrency`, `keel-ios:data-and-sync`, `keel-ios:testing`

**Files:**
- Create: `app/CloakTests/Feature/Conversation/KeyChangeResendTests.swift`
- Modify: `Feature/Conversation/{ChatConnection,SessionSetup}.swift`,
  `Foundation/Encryption/{MessageCrypto,SessionEstablisher}.swift` (an app error for a key that differs),
  `app/CloakTests/KeyChangeTrustTests.swift`, `docs/ENCRYPTION.md` §6.5

**Interfaces:**
- Consumes: `replaceSession(with:recipientSub:)`, receipts, `PreKeyBundleClient.fetchBundle`.

- [ ] **Step 1:** Pins, as in Task 1.
- [ ] **Step 2: Write the failing tests** (real libsignal stores; a fake server that compares keys as Task 1 does).

```swift
func refusedMessage_isSentAgain_andTheContactOpensIt()        // same id; status sending → sent, never failed
func refusedAfterLeaving_isStillSentAgain()
func severalRefused_fetchOnce_andKeepTheirOrder()             // 3 messages, 1 fetch
func messageTypedDuringTheFetch_goesOutLast()
func refusedTwice_fails_andIsNotSentAThirdTime()
func unavailableKeys_failTheMessage()                         // and the next message tries again
func lateRefusal_staysFailed_andIsNotSentAgain()
func secondKeyChangeLater_isHandledToo()
func storedKeyDiffersFromTheSession_isRecovered()             // on encrypt, and on first set-up; one fetch
func refusedAfterTheContactWroteFirst_isSentAgainWithoutAFetch()
// KeyChangeTrustTests
func swappedKeyInARepeatedPreKeyMessage_opens_andReplaceSessionRestoresSending()
```

- [ ] **Step 3:** Run the suite. Expected: FAIL.
- [ ] **Step 4: Implement this order.** On a refusal of a message made for the key now in use: (1) hold new messages back;
  (2) fetch the bundle once and call `replaceSession`; (3) wait until every message sent for the old key has its answer
  or its deadline; (4) send the refused ones again, in their first order; (5) let the held ones go. A refusal naming a
  key already replaced joins the running round and starts no new fetch. If (2) fails, all refused ones fail.
- [ ] **Step 5:** Run the whole `CloakTests` target and SwiftLint. Expected: PASS, clean.
- [ ] **Step 6: Commit** `feat(app): send refused messages again with the contact's new keys`.

### Task 9: The chat and the list explain what happened

**Agent:** `keel-ios:implementer` · **Skills:** `keel-ios:screens-and-design-system`,
`keel-ios:accessibility-and-localization`, `keel-ios:data-and-sync`, `keel-ios:testing`

**Files:**
- Create: `app/CloakTests/Feature/Conversation/KeyChangeNoticeTests.swift`
- Modify: `Feature/Conversation/{ChatTimeline,ChatThreadView,ChatThreadViewModel,BacklogSync}.swift`,
  `Feature/Conversations/{ConversationListView,ConversationListViewModel}.swift`,
  `Foundation/Persistence/GRDBBacklogCursor.swift`, `AppGraph.swift`

**Interfaces:**
- Consumes: `KeyChangeReading`, `BacklogPage.hasMessagesForEarlierKeys`.
- Produces: `ChatTimelineItem.keyChange(id: String)`; `ChatTimeline.items(for:keyChanges:formatter:)`;
  `struct BacklogSyncResult { let outcome: BacklogSyncOutcome; let explainsEarlierMessages: Bool }` from `sync()`;
  `ConversationListViewModel.notice: String?`, separate from `error`.

- [ ] **Step 1:** Pins, as in Task 1.
- [ ] **Step 2: Write the failing tests.**

```swift
func changeFoundWhenSending_showsTheNotice()        // exact text; open chat, no reload
func changeFoundWhenReceiving_showsTheNotice()      // two arguments: open chat, backlog sync
func reopenedDatabase_keepsTheNoticeInItsPlace()    // between the messages before and after it, under the right day
func earlierMessages_areExplainedOnce()             // exact text; gone for a new view model on the same store
func earlierMessages_notExplained_untilASyncReachesTheEnd()   // unreachable or blocked first
func skippedCountAndEarlierMessages_bothShow()
func updatedInstall_withACursor_isNotToldAboutEarlierMessages()
```

- [ ] **Step 3:** Run the suites. Expected: FAIL.
- [ ] **Step 4: Implement.** "Told" is stored beside the backlog cursor; an install that already has a cursor counts as told.
  The notice is centred like the day separator, wraps at every text size, is read by VoiceOver as one text, and meets the
  contrast rule in `app/docs/DESIGN_SYSTEM.md`.
- [ ] **Step 5:** Run the whole `CloakTests` target and SwiftLint. Expected: PASS, clean.
- [ ] **Step 6: Commit** `feat(app): tell the user about changed keys and earlier messages`.

### Task 10: Docs, full checks and a run on the real stack

**Agent:** controller

**Files:** `app/README.md`, `server/README.md`, `docs/ENCRYPTION.md` (envelope, receipts, key changes),
`docs/specs/product.md` (capability rows; "Later": verifying a contact's keys), `docs/specs/roadmap.md` (Feature 4 and
Feature 8 build on receipts), this plan's log

- [ ] **Step 1:** Update the docs.
- [ ] **Step 2:** Run at the same time: `./gradlew check integrationTest` in `server/`, and `swiftlint lint --strict` then
  `SIM="iPhone 17e" ./scripts/coverage.sh` in `app/`. Expected: PASS; app coverage at least 90%. Then `keel-specs check`,
  `pins` and `coverage 2026-12-24-contact-key-change`: exit 0.
- [ ] **Step 3: Manual acceptance** on two new simulators, never alice's or bob's, with a throwaway database and two new
  users: chat both ways; send and go straight back; relaunch and see no "couldn't be opened" line; delete and reinstall
  Cloak on one phone; send from the other and see it arrive with one notice; do it again with the reinstalled phone
  writing first; check the earlier-messages line shows once; stop the server and see a message fail within 10 s; check
  the app and server logs hold no key, `sub` or text. Remove everything this created.
- [ ] **Step 4:** Log the results, then hand over to `/keel-core:definition-of-done`.
