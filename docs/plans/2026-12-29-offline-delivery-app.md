# Offline delivery (app) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Messages go out by themselves or clearly say that they did not, and received ones show up live, once, and are then
deleted from the server.

**Architecture:** One `ServerConnection` for the whole app, kept open while Cloak is in the foreground. An
`OutgoingQueue` over the encrypted database sends each contact's messages one at a time and encrypts on each try. One
`MessageReceiver` checks, decrypts, saves and queues the confirmation in a single transaction for live and fetched
messages. Tasks 1 to 6 build and test the parts; Task 7 swaps them in for the per-chat connections; 8 and 9 do the screens.

**Tech Stack:** Swift 6, SwiftUI (iOS 17), GRDB 6.24.1 with SQLCipher, libsignal, URLSessionWebSocketTask, Network framework,
Swift Testing. No new dependency.

**Spec:** `docs/specs/changes/2026-12-29-offline-delivery-app/design.md` (+ its deltas in `specs/`)

**Change:** `docs/specs/changes/2026-12-29-offline-delivery-app/`

## Pinned inputs

| Input | Version | Commit |
|-------|---------|--------|
| `docs/specs/changes/2026-12-29-offline-delivery-app/design.md` | 1.2 | `27258286843e` |
| `docs/specs/changes/2026-12-29-offline-delivery-app/specs/messaging/spec.md` | — | `df5fffc8a9dc` |
| `docs/specs/changes/2026-12-29-offline-delivery-app/specs/message-history/spec.md` | — | `28b650fa06d1` |
| `docs/specs/capabilities/messaging/spec.md` | — | `28b650fa06d1` |
| `docs/specs/capabilities/message-history/spec.md` | — | `28b650fa06d1` |
| `docs/contracts/feature4-saved-messages.md` | 1.2 | `28b650fa06d1` |
| `docs/contracts/slice2-prekey-bundle.md` | 1.1 | `df5fffc8a9dc` |
| `docs/contracts/slice3-message-envelope.md` | 1.7 | `66a1d5ebab3f` |
| `docs/contracts/slice3-message-history.md` | 1.4 | `28b650fa06d1` |

## Scenario coverage

"Existing" tests keep their tag and are adapted in that task to the new types, keeping what they prove.

| Capability / Scenario | Task | Test | Tag |
|-----------------------|------|------|-----|
| `messaging` / One connection serves every chat | Task 7 | `MessagingTests.movingBetweenChats_usesOneConnection` | `spec:messaging/one-connection-serves-every-chat` |
| `messaging` / Lost connection comes back | Task 5 | `ServerConnectionTests.lostConnection_connectsAgain` | `spec:messaging/lost-connection-comes-back` |
| `messaging` / Network return reconnects at once | Task 5 | `ServerConnectionTests.networkReturns_whileWaiting_connectsAtOnce` | `spec:messaging/network-return-reconnects-at-once` |
| `messaging` / Silent connection is replaced | Task 5 | `ServerConnectionCheckTests.unansweredPing_replacesTheConnection` | `spec:messaging/silent-connection-is-replaced` |
| `messaging` / Disconnection shows quietly | Task 8 | `ConnectingLineTests.disconnectedFor3Seconds_showsConnecting_andNoError` | `spec:messaging/disconnection-shows-quietly` |
| `messaging` / Connection closes in the background | Task 7 | `MessagingLifecycleTests.background_finishesTheTry_thenCloses` | `spec:messaging/connection-closes-in-the-background` |
| `messaging` / Offline message waits | Task 6 | `OutgoingQueueTests.noConnection_messageWaits_thenIsSent` | `spec:messaging/offline-message-waits` |
| `messaging` / Waiting uses no tries | Task 6 | `OutgoingQueueTests.manyFailedConnects_useNoTries` | `spec:messaging/waiting-uses-no-tries` |
| `messaging` / Queue survives a relaunch | Task 6 | `OutgoingQueueTests.relaunch_sendsWaitingMessagesInOrder` | `spec:messaging/queue-survives-a-relaunch` |
| `messaging` / Quick messages keep their order | Task 6 | `OutgoingQueueTests.quickMessages_areSentInOrder` | `spec:messaging/quick-messages-keep-their-order` |
| `messaging` / Other contacts do not wait | Task 6 | `OutgoingQueueTests.retryForOneContact_doesNotHoldAnother` | `spec:messaging/other-contacts-do-not-wait` |
| `messaging` / Missing receipt is tried again | Task 6 | `OutgoingRetryTests.noReceiptIn10Seconds_sendsAgainWithTheSameId` | `spec:messaging/missing-receipt-is-tried-again` |
| `messaging` / Fifth failure marks it not sent | Task 6 | `OutgoingRetryTests.fifthFailure_isNotSent_andTheNextGoesOut` | `spec:messaging/fifth-failure-marks-it-not-sent` |
| `messaging` / Lost connection is not a try | Task 6 | `OutgoingRetryTests.missedReceipt_onALostConnection_isNoTry` | `spec:messaging/lost-connection-is-not-a-try` |
| `messaging` / Server closing the connection is a try | Task 6 | `OutgoingRetryTests.serverClosesOnAMessage_countsAsATry` | `spec:messaging/server-closing-the-connection-is-a-try` |
| `messaging` / Server that cannot store uses no tries | Task 11 | `OutgoingRetryTests.serverCannotStore_messageWaits_andUsesNoTry` | `spec:messaging/server-that-cannot-store-uses-no-tries` |
| `messaging` / Keys the server cannot hand out use no tries | Task 12 | `OutgoingRetryTests.keysUnavailableForNow_messageWaits_andUsesNoTry` | `spec:messaging/keys-the-server-cannot-hand-out-use-no-tries` |
| `messaging` / Message expires after 24 hours | Task 6 | `OutgoingRetryTests.waiting24Hours_isNotSent` | `spec:messaging/message-expires-after-24-hours` |
| `messaging` / User sends it again | Task 6 | `OutgoingRetryTests.tryAgain_movesToTheEnd_withFreshTriesAndTime` | `spec:messaging/user-sends-it-again` |
| `messaging` / Automatic try keeps the time | Task 6 | `OutgoingRetryTests.automaticTry_keepsTheTimeWritten` | `spec:messaging/automatic-try-keeps-the-time` |
| `messaging` / Rejected message offers no new try | Task 6 | `OutgoingRetryTests.rejected_isNotSentAtOnce_withoutTryAgain` | `spec:messaging/rejected-message-offers-no-new-try` |
| `messaging` / Too long a text cannot be sent | Task 8 | `ComposerTests.textOverTheLimit_disablesSend_andSaysWhy` | `spec:messaging/too-long-a-text-cannot-be-sent` |
| `messaging` / Shortened text can be sent | Task 8 | `ComposerTests.shortenedText_enablesSend` | `spec:messaging/shortened-text-can-be-sent` |
| `messaging` / Longest first message fits | Task 6 | `MessageLengthTests.longestFirstMessage_fitsOneFrame` | `spec:messaging/longest-first-message-fits` |
| `messaging` / Concurrent first sends fetch once | Task 6 (existing) | `ChatThreadViewModelTests.firstMessagesAtOnce_fetchKeysOnce` | `spec:messaging/concurrent-first-sends-fetch-once` |
| `messaging` / Existing session is reused | Task 6 (existing) | `ChatThreadViewModelTests.sessionFromAnEarlierVisit_isUsed` | `spec:messaging/existing-session-is-reused` |
| `messaging` / Unanswered session gets new keys | Task 6, tag in Task 11 | `SessionAgeTests.unansweredFor31Days_whileTheAppStaysOpen_getsOneNewSession` | `spec:messaging/unanswered-session-gets-new-keys` |
| `messaging` / Refused message is sent again | Task 6 | `KeyChangeResendTests.refused_isSentAgainWithNewKeys` | `spec:messaging/refused-message-is-sent-again` |
| `messaging` / Refused after leaving the chat | Task 7 | `MessagingTests.refusedAfterLeavingTheChat_isSentAgain` | `spec:messaging/refused-after-leaving-the-chat` |
| `messaging` / Several waiting messages keep their order | Task 6 | `KeyChangeResendTests.severalWaiting_fetchKeysOnce_andKeepOrder` | `spec:messaging/several-waiting-messages-keep-their-order` |
| `messaging` / Second refusal fails the message | Task 6 | `KeyChangeResendTests.secondRefusal_isNotSent` | `spec:messaging/second-refusal-fails-the-message` |
| `messaging` / Unavailable new keys are tried again | Task 6 | `KeyChangeResendTests.keysUnavailable_isAFailedTry` | `spec:messaging/unavailable-new-keys-are-tried-again` |
| `messaging` / Forged new keys are not trusted | Task 6 | `KeyChangeResendTests.forgedKeys_changeNothingStored` | `spec:messaging/forged-new-keys-are-not-trusted` |
| `messaging` / Stored key differs from the session | Task 6 | `KeyChangeResendTests.storedKeyDiffers_fetchesOnce_andSends` | `spec:messaging/stored-key-differs-from-the-session` |
| `message-history` / List updates live | Task 7 | `ConversationListLiveTests.messageArrives_conversationMovesToTheTop` | `spec:message-history/list-updates-live` |
| `message-history` / Message for another chat is saved | Task 7 | `MessagingTests.messageForAnotherChat_isSaved` | `spec:message-history/message-for-another-chat-is-saved` |
| `message-history` / Second copy is skipped | Task 2 | `MessageReceiverTests.secondCopy_isNotDecrypted` | `spec:message-history/second-copy-is-skipped` |
| `message-history` / Same message both ways at once | Task 2 | `MessageReceiverTests.bothWaysAtOnce_decryptsOnce` | `spec:message-history/same-message-both-ways-at-once` |
| `message-history` / Saved message is confirmed | Task 3 | `ConfirmationSenderTests.savedMessage_isConfirmed` | `spec:message-history/saved-message-is-confirmed` |
| `message-history` / Repeated copy is confirmed | Task 3 | `ConfirmationSenderTests.repeatedCopy_isConfirmedAgain` | `spec:message-history/repeated-copy-is-confirmed` |
| `message-history` / Unopened message is confirmed after telling | Task 9 | `UnopenedNoticeTests.unopened_isConfirmedOnlyOnceShown` | `spec:message-history/unopened-message-is-confirmed-after-telling` |
| `message-history` / Locked screen does not count as told | Task 9 | `UnopenedNoticeTests.lockedScreen_doesNotCountAsTold` | `spec:message-history/locked-screen-does-not-count-as-told` |
| `message-history` / Unsaved message is not confirmed | Task 2 | `MessageReceiverTests.failedSave_queuesNoConfirmation` | `spec:message-history/unsaved-message-is-not-confirmed` |
| `message-history` / Failed confirmation is repeated | Task 3 | `ConfirmationSenderTests.unansweredConfirmation_isRepeated_alsoAfterRelaunch` | `spec:message-history/failed-confirmation-is-repeated` |
| `message-history` / New keys drop confirmations | Task 3 | `ConfirmationSenderTests.newIdentity_dropsConfirmations` | `spec:message-history/new-keys-drop-confirmations` |
| `message-history` / Earlier history is confirmed once | Task 3 | `ConfirmationSenderTests.updatedInstall_confirmsItsHistoryOnce` | `spec:message-history/earlier-history-is-confirmed-once` |
| `message-history` / Expiry is told once | Task 9 | `ExpiryNoticeTests.newExpiry_isToldOnce` | `spec:message-history/expiry-is-told-once` |
| `message-history` / Later expiry is told again | Task 9 | `ExpiryNoticeTests.laterExpiry_isToldAgain` | `spec:message-history/later-expiry-is-told-again` |
| `message-history` / Stored history causes no false notice | Task 4 | `ExpiryStoreTests.updatedInstall_takesTheFirstTimeAsTold` | `spec:message-history/stored-history-causes-no-false-notice` |
| `message-history` / Time without fractional seconds is read | Task 4 | `MessageHistoryClientTests.expiryTime_isReadWithAndWithoutFraction` | `spec:message-history/time-without-fractional-seconds-is-read` |
| `message-history` / Reconnecting fetches missed messages | Task 4 | `SyncSchedulerTests.connected_syncs_andAgainAfterTheSettleWindow` | `spec:message-history/reconnecting-fetches-missed-messages` |
| `message-history` / Failed fetch is repeated | Task 4 | `SyncSchedulerTests.failedSync_isRepeatedWithBackoff` | `spec:message-history/failed-fetch-is-repeated` |
| `message-history` / Backlog is decrypted, persisted and the cursor advanced | Task 2 (existing) | `BacklogSyncTests` | `spec:message-history/backlog-is-decrypted-persisted-and-the-cursor-advanced` |
| `message-history` / Stored message is not decrypted again | Task 2 (existing) | `BacklogSyncTests` | `spec:message-history/stored-message-is-not-decrypted-again` |
| `message-history` / Undecryptable message is skipped | Task 2 (existing) | `BacklogSyncTests` | `spec:message-history/undecryptable-message-is-skipped` |
| `message-history` / Persist failure stops sync | Task 2 (existing), 9 | `BacklogSyncTests; ConversationListViewModelTests.blockedSync_saysSavingFailed` | `spec:message-history/persist-failure-stops-sync` |
| `message-history` / Failed save loses nothing | Task 2 | `MessageReceiverTests.failedSave_messageStillOpensAfterwards` | `spec:message-history/failed-save-loses-nothing` |
| `message-history` / Store failure is not an unopened message | Task 2 | `MessageReceiverTests.failedKeyRead_isNotUnopened` | `spec:message-history/store-failure-is-not-an-unopened-message` |
| `message-history` / User is told how many were skipped | Task 9 | `UnopenedNoticeTests.list_countsEachUntoldMessageOnce` | `spec:message-history/user-is-told-how-many-were-skipped` |
| `message-history` / Earlier messages are explained once | Task 4 (existing) | `ConversationListViewModelTests, SignOutFlowTests` | `spec:message-history/earlier-messages-are-explained-once` |
| `message-history` / Thread is restored from the store | Task 7 (existing) | `ChatThreadViewModelPersistenceTests` | `spec:message-history/thread-is-restored-from-the-store` |
| `message-history` / Thread is ordered by send time | Task 1 (existing) | `GRDBMessageRepositoryTests` | `spec:message-history/thread-is-ordered-by-send-time` |
| `message-history` / Late arrival slots into place | Task 7 (existing) | `ChatThreadViewModelPersistenceTests` | `spec:message-history/late-arrival-slots-into-place` |
| `message-history` / Accepted message is marked sent | Task 6 | `OutgoingQueueTests.accepted_isSent` | `spec:message-history/accepted-message-is-marked-sent` |
| `message-history` / Rejected message is marked not sent | Task 6 | `OutgoingRetryTests.rejected_isStoredAsRejected` | `spec:message-history/rejected-message-is-marked-not-sent` |
| `message-history` / Leaving the chat does not stop a message | Task 7 | `MessagingTests.leavingTheChat_goesOnSending` | `spec:message-history/leaving-the-chat-does-not-stop-a-message` |
| `message-history` / Late refusal leaves the message not sent | Task 6 | `OutgoingRetryTests.lateRefusal_changesNothing` | `spec:message-history/late-refusal-leaves-the-message-not-sent` |
| `message-history` / Late acceptance corrects an unsent message | Task 6 | `OutgoingRetryTests.lateAcceptance_isSent_andStopsTries` | `spec:message-history/late-acceptance-corrects-an-unsent-message` |
| `message-history` / Conversations are newest first | Task 9 (existing) | `ConversationListViewModelTests` | `spec:message-history/conversations-are-newest-first` |
| `message-history` / Unsent latest message is marked | Task 9 | `ConversationListViewModelTests.latestNotSent_rowIsMarked` | `spec:message-history/unsent-latest-message-is-marked` |
| `message-history` / Read failure is surfaced | Task 9 (existing) | `ConversationListViewModelTests` | `spec:message-history/read-failure-is-surfaced` |

## Global Constraints

- A confirmation is queued only in the transaction that saves the message, or once the user was shown that it can't be opened.
- A message is decrypted only inside the transaction that saves it.
- Values from the design: receipt timeout 10 s; 5 tries; a try starts at least 10, 12, 16, 22 s after the one before it
  started; 24 hours; payload limit 40,000 bytes; frame limit 65,536 bytes; reconnect backoff 1 to 30 s with jitter; ping every
  30 s, answer within 5 s; "Connecting…" after 3 s; second fetch 4 s after connecting; at most 200 ids a confirmation;
  records of unopened messages kept 30 days.
- Copy, verbatim: "Waiting to send", "Sending…", "Sent", "Not sent", "Try again", "Connecting…", "This message is too long.
  Shorten it to send.", "Some messages sent to you weren't delivered within 30 days and were deleted.", "Couldn't save new
  messages on this iPhone. Cloak will keep trying." New strings are `LocalizedStringResource`s.
- No text, `sub` or key in a log: message ids, outcomes and `Log.kind(of:)` only.
- Time is injected: `any Clock<Duration>` for waits (tests use `ManualClock`), `now: () -> Date` for the 24 hours and the
  30 days. No test sleeps for real.
- Read the database with `readUnlessClosed`. Lock order is always `SignalKeyStore.exclusively`, then the database queue.
- Paths are relative to `app/`. `Conversation/` means `Cloak/Feature/Conversation/`, `Persistence/` means
  `Cloak/Foundation/Persistence/`, and so on; tests mirror them under `CloakTests/`.
- After adding or removing files: `xcodegen generate && pod install` (ask the user first if Xcode is open).
- Targeted run: `xcodebuild test -workspace Cloak.xcworkspace -scheme Cloak -destination 'platform=iOS Simulator,name=iPhone 17'
  -derivedDataPath build/derived -quiet -only-testing:CloakTests/<Suite>`. It passes with exit code 0. Automated tests never
  run on the iPhone 17 Pro or Pro Max simulators (the user's). Never two xcodebuild runs at once; run them in the background.
- Every task starts with `keel-specs pins docs/plans/2026-12-29-offline-delivery-app.md` and ends with the full gate green and a commit whose message ends
  with the session's attribution lines. Existing tests that a task breaks are updated in it, keeping what they prove; one
  whose behaviour the deltas removed is deleted, and the commit message says so.
- iOS rules digest (`.claude/rules/app/ios.md`), verbatim. Until R1 there are no packages, no `scripts/check-layers` and no
  UI-test target, so keep the folder layering by hand; `X-App-Version` is H10:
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

- The iPhone's clock is moved while messages wait: nothing is lost or sent twice; at worst a message says "Not sent · Try
  again". Task 6, `OutgoingRetryTests.clockMoved_losesNothing`.
- "Try again" tapped twice quickly: the message is queued once. Task 6, `OutgoingRetryTests.tryAgainTwice_queuesOnce`.
- A message arriving while its chat is opening: it shows, once. Task 7, `MessagingTests.messageDuringOpening_showsOnce`.
- Signing out while messages wait, a reconnect is due and a confirmation is unanswered: nothing connects or is sent
  afterwards. Task 7, `MessagingTests.signOut_stopsEverything`.
- Coming back to hundreds of messages: all are confirmed, in batches of at most 200. Task 3,
  `ConfirmationSenderTests.manyMessages_areConfirmedInBatches`.

## Living-plan log

| Date | Type | Note |
|------|------|------|
| 2026-12-29 | deviation | The design says that libsignal works on a staging store when receiving. The plan gives it a store on the open transaction's connection instead: the same all-or-nothing result, and it can load any prekey a message names. |
| 2026-12-29 | deviation | Task 2: `MessageCrypting.open(…saving:)` was not kept. `MessageReceiver` looks for the id in the same transaction, so it uses `MessageCrypto.decrypt(…, in:)`, and `MessageCrypting` only encrypts. |
| 2026-12-29 | deviation | Task 3: `ConfirmationStore` gives and takes `PendingConfirmation` (row id, message id and copies), so an answer removes only what was asked and a copy that arrives meanwhile is confirmed again. `stillOwes(_:)` is checked before each send, so nothing dropped for new keys goes out later. `MessageReceiver` uses `crypto.store.database` and takes no database. |
| 2026-12-29 | deviation | Task 4: `SyncScheduler.isBlocked` stays true through an unreachable fetch and is cleared only by a completed one. `hasBeenFailingLong` was added, and `storeFailed()` also fetches after 4 seconds. |
| 2026-12-29 | deviation | Task 5: a restart (1012) counts as closed by the server, because URLSession reports it as 1005. The tests are three suites; `unansweredPing_replacesTheConnection` is in `ServerConnectionCheckTests`. |
| 2026-12-29 | deviation | Task 6: a key fetch that fails because the sign-in has ended is not a try; the message waits for `OutgoingQueue.signedInAgain()` or a new connection, as the design says. Every failed try is counted only if the connection answers a check. `OutgoingResults.swift` was added, and the tests are in more files (`OutgoingAgeTests`, `OutgoingEarlierTryTests`, `OutgoingStorageTests`, `OutgoingSignInTests`). |
| 2026-12-29 | added | Task 6: libsignal refuses to encrypt on a session left unanswered for 30 days (`SessionAgeTests` shows it), so `hasSession` now treats one as missing and new keys are fetched. The app had this fault before this change. |
| 2026-12-29 | deviation | Task 7: `Messaging` also has `queue` and `confirmationsAdded()`, and `AppEdges` got `makeTransport` so that tests of the graph open no real connection. `MessageRepository.updateStatus` had no caller left and is gone. The list's text for a fetch that cannot save already has its new words. |
| 2026-12-29 | added | Task 7: `hasSession` throws when the stored session cannot be read, so a passing read error is a failed try and replaces no session. Results the store refused are also tried again when a later one is saved. |
| 2026-12-29 | deviation | Task 8: "Sending…" shows on every message being sent, as the spec says, not only on the latest. `MessageContent` writes `sentAt` in whole milliseconds, so that a text measured while it is written has the same size when it is sent. The colour `TextAction` was added. |
| 2026-12-29 | deviation | Task 9: `UnopenedTelling` and `ProblemTextView` were added, used by the list and the chat, and `screenLeft()` and `isAppInFront` beside `screenChanged(isInFront:)`, because one Bool cannot tell a covered screen from one that was left. Only the ids behind the shown count are marked told. "Connecting…" is announced once per outage. |
| 2026-12-29 | deviation | Task 9: a notice is told only after it was visible for 1 second without a break on the screen in front, not when it enters the state; the expiry notice also needs the end of its row in view. This makes the design's "on screen, unlocked and in front" exact: before, a message could be confirmed whose count nobody saw. The lines under the list, and in the chat, scroll when they do not fit, the count first. `deleteNoticed` runs after the first telling. |
| 2026-12-29 | added | Task 10: `slice3-message-envelope.md` 1.6, wording only: `sentAt` is in whole milliseconds, and receipts come in the order of the frames, which the queue relies on and the server's code guarantees; its pin was refreshed. The lines under the list are left out when there are none, because the empty area took touches. |
| 2026-12-29 | ruling | Ruling 1: Task 3 changes saveLocalIdentity, Task 1 does not — the behaviour and its test are in Task 3 — nothing if wrong. |
| 2026-12-29 | ruling | Ruling 2: finish(.sent) works from every status except sent — the spec's late acceptance has no exception — a rejected message could turn to sent, which is then true. |
| 2026-12-29 | ruling | Ruling 3: SyncScheduler also has hasBeenFailingLong (failing for 3 s on its clock), and Messaging reads it — it already has the clock — a small extra property. |
| 2026-12-29 | deferred | Task 1: minor (deferred): DatabaseUpgradeTests seeds one sending row, so the upgrade's queue order is untested |
| 2026-12-29 | deferred | Task 1: minor (deferred): no partial index on message(queue_order) |
| 2026-12-29 | deferred | Task 1: minor (deferred): recordTry returns 0 for an unknown id and counts tries on rows not queued — carry into Task 6 |
| 2026-12-29 | deferred | Task 1: minor (deferred): README says sending rows are queued on first opening, true only from Task 7 — carry into Task 7 |
| 2026-12-29 | deferred | Task 1: minor (deferred): a rejected bubble's status visibility is untested — Task 8 rewrites it |
| 2026-12-29 | ruling | Task 2: Ruling: MessageCrypting.open(…saving:) is removed, against the brief — the receiver must look for the id in the same transaction, so only tests call it, and two ways to open a message invite a path that skips the check — tests get a small helper; easy to add back |
| 2026-12-29 | ruling | Task 2: Ruling: a key that comes with a message that cannot be opened is not kept and shows no notice — "either completes or changes nothing" (delta), and docs/ENCRYPTION.md already says so — the notice comes with the next message that opens |
| 2026-12-29 | ruling | Task 2: Ruling: the open chat's old store-failure text stays until Task 7, and marking told in the chat until Task 9 — both are in those briefs |
| 2026-12-29 | ruling | Task 2: Ruling: MessageReceiver loses its database parameter and uses crypto.store.database, against the brief's signature — the one-transaction guarantee needs that queue, so a mismatch must be impossible — a one-line change to undo; done with Task 3 |
| 2026-12-29 | deferred | Task 2: minor (deferred): the unopened count vanishes after the second sync 4 s later, already marked told — carry into Task 9 |
| 2026-12-29 | ruling | Task 3: Ruling: ConfirmationStore changes so that an answer removes only what was asked — a copy queued again during a request must be confirmed again (delta, "Repeated copy is confirmed") — pending_confirmation gains a copies count; one more column and value type if it proves needless |
| 2026-12-29 | ruling | Task 3: Ruling: the identity-change finding is fixed although no app flow reaches it today — the contract warns that old ids can delete the replacement copy, and the ordering that prevents it is unwritten — costs one store method and a row id |
| 2026-12-29 | ruling | Task 3: Ruling: pending_confirmation gets a never-reused id (INTEGER PRIMARY KEY AUTOINCREMENT) beside copies, and remove matches id and copies — copies alone restarts at 1 after removeAll — one column if needless |
| 2026-12-29 | deferred | Task 3: minor (deferred): a refused batch logs up to 200 ids in one line, which unified logging may truncate — log count and error kind first, ids in chunks |
| 2026-12-29 | ruling | Task 4: Ruling: isBlocked stays true through an unreachable fetch and is cleared only by a completed one, against the brief's comment ("the last fetch") — the design shows the store notice until storing works — one line to undo; small rework before review |
| 2026-12-29 | ruling | Task 4: Ruling: storeFailed() also arms the 4 s fetch, kept — the server withholds a new message for about 3 s, so the 1 s repeat alone could complete without it — one extra fetch |
| 2026-12-29 | ruling | Task 4: Ruling: an unreadable messagesExpiredAt reads as none and is logged, kept — it must not block the page's messages — a notice may come late |
| 2026-12-29 | ruling | Task 4: Ruling: three minors join round 1 — the history request's missing timeout (the scheduler joins a running fetch, so Task 7's "Connecting…" and the refetch depend on it; 15 s like the other clients), a messagesExpiredAt that is not a string (the ruling on unreadable values covers it), and a test for closing while the settle fetch waits — a few lines |
| 2026-12-29 | deferred | Task 4: minor (deferred): reading fractional seconds with Date.ISO8601FormatStyle is unproven on iOS 17 (only iOS 26.5 is installed) — a pre-release check |
| 2026-12-29 | deferred | Task 4: minor (deferred): when only some cursor writes of a last page fail, the fetch still counts as completed with the mark behind; the next one fetches those again |
| 2026-12-29 | ruling | Task 5: Ruling: close code 1005 counts as closedByServer, so a 1012, which URLSession reports as 1005, does too, against the brief — our server's code never sends 1012, and the other choice lets a message that provokes a bare close be tried without end — at worst one of 5 tries lost to a restart behind a proxy |
| 2026-12-29 | ruling | Task 5: Ruling: a failed attempt does not call onLoss — it was never open, and waiting offline is not a try — Task 6 and 7 read state and hasBeenAwayLong for it |
| 2026-12-29 | ruling | Task 5: Ruling: an attempt is bounded by its calls (15 s handshake, 10 s renewal; about 50 s at worst), with no timer of its own — connectNow does nothing meanwhile — a timer is easy to add |
| 2026-12-29 | ruling | Task 5: Ruling: a network return during an attempt makes the next one at once if that attempt fails, beyond the brief — the requirement says "at once when the network returns" — reuses isMadeAgainIfItFails; done with Task 6 |
| 2026-12-29 | ruling | Task 6: Ruling: a key fetch that fails because the sign-in has ended (RenewalError.rejected) is not a try, against the brief — the design's failure table says messages wait and go on after signing in again — one method (signedInAgain) and a hold in the queue; done before review |
| 2026-12-29 | ruling | Task 6: Ruling: hasSession treats a session libsignal will not encrypt with (unanswered for 30 days) as none, if a test proves the refusal — otherwise every try and every "Try again" to that contact fails for good — a few lines in SessionEstablisher, own commit; existed before this branch |
| 2026-12-29 | ruling | Task 6: Ruling: hasSession throws when the session cannot be read, instead of "no session" — it is asked before every message now, and a passing read error must not replace a working session or use up a one-time prekey — a failed try instead; done with Task 7, which deletes ChatConnection, the other caller |
| 2026-12-29 | deferred | Task 6: minor (deferred): the queue matches receipts to writes by order, which the server does but slice3-message-envelope.md does not promise — say so in the contract, ideally with a server test; decide in Task 10 |
| 2026-12-29 | deferred | Task 6: minor (deferred): hasFetchedKeys lasts until the message has its result, so a second key change hours later ends as "Not sent · Try again" without a new fetch |
| 2026-12-29 | ruling | Task 7: Ruling: two minors join round 1 — wake the confirmations also for a repeated unopened message, and a comment on background time ending early — one line each |
| 2026-12-29 | ruling | Task 7: Ruling: a corrupt (not just unreadable) session record is not repaired — it could not be before either, since replaceSession loads the same record, and SQLCipher makes a half-corrupt record unlikely — messages to that contact end as "Not sent"; a product decision if it ever happens |
| 2026-12-29 | deferred | Task 7: minor (deferred): a late old-key message together with a missed receipt can end as "Not sent · Try again" |
| 2026-12-29 | ruling | Task 8: Ruling: "Sending…" shows on every message being sent, against the brief — the spec shows each outgoing message's state and limits only "Sent" to the latest — one condition |
| 2026-12-29 | ruling | Task 8: Ruling: sentAt is sent in whole milliseconds, beyond the brief — Send and the queue must measure the same size — one encoder strategy |
| 2026-12-29 | ruling | Task 8: Ruling: three minors join round 1 — scroll only when "Try again" appears, the bubble's state after a failed history read, and a test that an older app's fractional time still opens — a few lines |
| 2026-12-29 | deferred | Task 8: minor (deferred): the contract does not say that sentAt is milliseconds since 1970, now whole — decide in Task 10 with the receipt order |
| 2026-12-29 | deferred | Task 8: minor (deferred): at the largest text sizes "Connecting…" is taller than the 44 pt that count as "at the end", so "Try again" can appear out of view |
| 2026-12-29 | ruling | Task 9: Ruling: "Connecting…" is announced once per outage by the screen in front, not at every appearance — the plan says announced once — one flag to undo |
| 2026-12-29 | ruling | Task 9: Ruling: told means the ids behind the count on screen, not whatever is untold at the time of writing — the server deletes the last copy afterwards — none |
| 2026-12-29 | deferred | Task 9: minor (deferred): at the largest text size with every notice at once, the expiry notice is partly out of view and must be scrolled to |
| 2026-12-29 | ruling | Task 9: Ruling: a notice is told only after it was visible for 1 second without a break on the screen in front, against the brief (told when it enters the state) — the design says told means "on screen, unlocked and in front", and the server deletes the last copy afterwards — at worst a notice is shown twice |
| 2026-12-29 | ruling | Task 9: Ruling: the expiry notice stays at the top of the list and is told only when the end of its row was in view — moving it to the fixed lines would crowd the largest text sizes — a layout change if it proves awkward |
| 2026-12-29 | ruling | Task 9: Ruling: four minors join round 1 — the count first in the lines under the list, which scroll when they do not fit; deleteNoticed only after the first telling; the count announced to VoiceOver; the asterisks in "Try again, <text>" — a few lines each |
| 2026-12-29 | deferred | Task 9: minor (deferred): build warnings in three older test files (KeycloakTokenClientTests, SignInSessionSignOutTests, TestWindow's tap) |
| 2026-12-29 | ruling | Task 10: Ruling: the contract gets the receipt order and the form of sentAt, wording only and only if the server's code guarantees the order — the queue relies on it — a version bump and refreshed pins |
| 2026-12-29 | ruling | Task 10: Ruling: server/README.md (3 places), queue/CLAUDE.md and the comment in SessionFrameSender.java are corrected in this branch — they say what the app does not do yet, which this branch makes untrue — text only |
| 2026-12-29 | deferred | Task 10: minor (deferred): no server test proves that receipts come in the order of the frames when several are sent at once. Done on 2026-12-30: `framesSentWithoutWaiting_areAnsweredInTheirOrder` (`739f21e`) |
| 2026-12-29 | ruling | Task 10: review 1: approved, 6 minors. Ruling: five are corrected now (README, design system, acceptance, a test for the chat's hasLines) and the server documents with a server test for the receipt order, because the contract now promises it — small; fix base 24db081 |
| 2026-12-29 | deferred | Task 10: minor (deferred): an exception before SessionFrameSender (such as JSON serialisation) is swallowed without closing, so a later receipt could follow; practically unreachable |
| 2026-12-30 | deferred | Ledger: every Ruling and minor (deferred) line up to here is copied into the plan's living-plan log |
| 2026-12-30 | deferred | Task 10: minor (deferred): the order test does not force deliveries and receipts to overlap on one session |
| 2026-12-30 | deferred | Task 10: minor (deferred): a repeated message whose recipient changed keys in between gets recipientKeysChanged, not "accepted"; the app then sends it with the new keys (older wording, narrow) |
| 2026-12-30 | ruling | DoD round 1: Ruling: app fixes now: unstable tests, Send label, stale history error, hasFetchedKeys per connection (the delta says "straight after"), check() on network return with an open socket, PathMonitor decision tested, contrast tokens, too-long line announced, BacklogSync log line, @unchecked comment — small and inside the design |
| 2026-12-30 | deferred | DoD round 1: minor (deferred): a flapping network can use up several one-time prekeys of a contact before the first message goes out |
| 2026-12-30 | deferred | DoD round 1: minor (deferred): receiving, sending and the list's rereads run on the main actor; not measured on a phone |
| 2026-12-30 | deferred | DoD round 1: minor (deferred): pull to refresh fetches nothing where WebSockets are blocked but REST works, until the long-poll fallback |
| 2026-12-30 | deferred | DoD round 1: minor (deferred): UnopenedNoticeView, ChatThreadView and ConversationListView have no preview (roadmap R1) |
| 2026-12-30 | deferred | DoD round 1: minor (deferred): one refused confirmation request drops up to 200 ids; accepted in the design |
| 2026-12-30 | ruling | DoD round 1: Ruling (user, 2026-12-30): messages wait while the server cannot store them for now: close code 1013, contract 1.7, design 1.1, Task 11 — the user should not have to repair an outage |
| 2026-12-30 | ruling | DoD round 1: Ruling (user, 2026-12-30): the 30-day session and the order of receipts are in the approved spec (design 1.1, delta, contract 1.6) |
| 2026-12-30 | added | `server/README.md` also got the two sentences that part 1 left for the next change there: the offset reset and the `NaN` age gauge. |
| 2026-12-30 | deviation | Task 11: close code 4503 instead of 1013. A trial on macOS and on the iOS 26.5 simulator showed that URLSession reports 1012, 1013 and 1014 as 1005 without a reason, and 1001, 1008, 1009, 1011 and 4000 and above as sent. |
| 2026-12-30 | added | Task 11: the wait for a free database connection is 3 s (was 30 s) and for an answer 7 s (was 10 s), for the whole server, because the app gives up on a receipt after 10 s. `DeliveryOutages`, shared with the Kafka consumer, now knows lock timeouts, collisions and a failed rollback, and no longer takes a program limit or a dropped database for an outage. |
| 2026-12-30 | deferred | DoD round 1: minor (deferred): SignInView, SetupKeysView and StartConversationView still use .red (3.57:1 on white); older, not in this change |
| 2026-12-30 | deferred | DoD round 1: minor (deferred): a switch from Wi-Fi to mobile data that iOS does not report as away and back is noticed only by the next ping (up to 35 s); needs a real iPhone |
| 2026-12-30 | deferred | DoD round 1: minor (deferred): after a failed store read, one more read can run just after the queue has ended; harmless |
| 2026-12-30 | ruling | Task 11: Ruling: close code 4503 instead of 1013, because URLSession reports 1013 as 1005 (tried on macOS and iOS 26.5) — the contract is unreleased — spec, contract and plan amended at 66a1d5ebab3f |
| 2026-12-30 | ruling | Task 11: Ruling: the two server-wide database timeouts and the corrected outage classification are accepted — with the old ones the app gives up before it hears of the outage — under load a REST call now fails after 3 s without a free connection |
| 2026-12-30 | deferred | Task 11: minor (deferred): a commit that takes 7 to 10 s is now cut off where it was not before; the repeat is answered "accepted", and the other statements are safe to repeat |
| 2026-12-30 | ruling | Task 11: Ruling: its app part gets no review of its own; the code, spec and iOS reviewers of round 2 review it with the other fixes (5d5575c..HEAD) — it is small, and they follow at once |
| 2026-12-30 | ruling | Task 11: Ruling: these fixes are re-reviewed in round 2 by the Spring Boot, Kafka and code reviewers |
| 2026-12-30 | deferred | Task 11: minor (deferred): in the Kafka consumer's reads a failed rollback still counts as an outage, as before |
| 2026-12-30 | ruling | DoD round 2: Ruling: key fetches during an outage wait too (503, design 1.2, contract slice2-prekey-bundle 1.1, Task 12) — it completes what the user chose, so the user is told and not asked again |
| 2026-12-30 | deferred | DoD round 2: minor (deferred): a message that always meets an outage-class error (such as a lock timeout) reconnects every 30 s until its 24 hours are over and holds up others; the price of waiting, unlikely with uniform inserts |
| 2026-12-30 | deferred | DoD round 2: minor (deferred): a database that answers slowly can cost a try, because several waits in a row pass 10 s; known limit in the design |
| 2026-12-30 | deferred | DoD round 2: minor (deferred): frames dropped on a closed session leave no log line; the app sends them again |
| 2026-12-30 | ruling | DoD round 2: Ruling: what the code reviewer set aside in round 1 stays as it is: it follows the approved design or predates this change |
| 2026-12-30 | ruling | Task 12: Ruling: an older fault is fixed in this branch: a failed request on /v1/keys/{sub} logged the sub — product rule, small, same file; and PUT /v1/keys also answers 503 when a lock is not free in time (contract rule of an unavailable dependency) |
| 2026-12-30 | deferred | Task 12: minor (deferred): a connection lost during the commit of a key fetch can use up a one-time prekey unseen; the next fetch takes another |
| 2026-12-30 | deferred | Task 12: minor (deferred): the Keycloak lookup's address holds a user's handle; that client is not traced today, and tracing it would export the handle (note for roadmap R3) |
| 2026-12-30 | ruling | Task 12: Ruling: a message refused for changed keys remembers that it needs new keys, and one immediate reconnect follows any loss during the check on the network's return — both inside the design; round 3 reviews them |
| 2026-12-30 | ruling | Task 12: Ruling: its two parts get no review of their own; round 3 reviews 4516284..HEAD |
| 2026-12-30 | ruling | DoD round 3: Ruling: the 503 of every endpoint is stated once in docs/contracts/README.md, not in each contract — one source of truth — no fixture, because clients decide by the status |
| 2026-12-30 | deferred | DoD round 3: minor (deferred): while keys cannot be fetched the connection is open, so the message says "Waiting to send" without "Connecting…"; honest, looked at in the manual acceptance |
| 2026-12-30 | ruling | DoD round 3: Ruling: the coverage table's OutgoingRetryTests is right: KeyOutageTests.swift extends that suite |
| 2026-12-30 | ruling | DoD round 3: Ruling: when closing with 4503 fails, the exception is still thrown on, so that Spring closes with 1011; that rare case logs a WARN and an ERROR |
| 2026-12-30 | deferred | DoD round 4: minor (deferred): the shared error table in docs/contracts/README.md says that the client asks again after a 503; the user lookup shows a failure instead, as its spec says. One line, for the next change that touches contracts, because it would need another review round |
| 2026-12-30 | deferred | DoD round 4: minor (deferred): when closing with 4503 fails, the warning still says that the message cannot be stored for now although the client got 1011; the app treats both as a lost connection |
| 2026-12-30 | deferred | DoD round 4: minor (deferred): LoggableFailure is a logging helper in common.config; a naming point |
| 2026-12-30 | deferred | DoD round 4: minor (deferred): one warning for each resend during a long outage; an alert should use the metric |
| 2026-12-30 | ruling | DoD round 4: Ruling: the reviewers' other declined points are deferred in this log already or predate this change |

---

### Task 1: The queue, confirmations and notices in the database

**Agent:** `keel-ios:implementer`, loading `keel-ios:data-and-sync`, `keel-ios:testing`, `keel-ios:architecture`

**Files:**
- Modify: `Persistence/GRDBMessageRepository.swift`, `Persistence/MessageRecord.swift`, `Cloak/AppGraph.swift` (`LocalStore`), `Cloak/Foundation/Encryption/SignalKeyStore.swift` (`saveLocalIdentity`)
- Create: `Persistence/OutgoingMessageStore.swift`, `Persistence/ConfirmationStore.swift`, `Persistence/UnopenedMessageStore.swift`
- Test: `OutgoingMessageStoreTests`, `ConfirmationStoreTests`, `UnopenedMessageStoreTests`, `DatabaseUpgradeTests`

**Interfaces — produces:**
```swift
enum MessageStatus: String { case sending, sent, failed, rejected }   // sending = in the queue; rejected = no "Try again"

struct QueuedMessage: Equatable, Sendable {
    let messageId: String; let peerSub: String; let text: String; let sentAt: Date; let queuedAt: Date; let tries: Int
}
protocol OutgoingMessageStore: Sendable {
    func enqueue(_ message: StoredMessage) throws               // status sending, queuedAt = sentAt, last in the queue
    func queued() throws -> [QueuedMessage]                     // in queue order
    func recordTry(messageId: String) throws -> Int             // the new count
    func finish(messageId: String, as status: MessageStatus) throws -> Bool   // whether it changed the row
    func requeue(messageId: String, at now: Date) throws -> Bool              // only from failed
}
protocol ConfirmationStore: Sendable {
    func pending(limit: Int) throws -> [String]                 // earlier history first, lower-case ids
    func remove(_ messageIds: [String]) throws
    func hasUnconfirmedHistory() throws -> Bool
}
struct UnopenedMessage: Equatable, Sendable { let messageId: String; let peerSub: String }
protocol UnopenedMessageStore: Sendable {
    func untold(from peerSub: String?) throws -> [UnopenedMessage]   // nil: from anyone
    func markTold(_ messageIds: [String]) throws                // and queues their confirmations, in one transaction
    func deleteNoticed(before: Date) throws
}
// For Task 2, on the caller's open transaction:
enum ConfirmationRows { static func add(_ messageId: String, in: Database) throws }
enum UnopenedRows { static func note(_ message: UnopenedMessage, at: Date, in: Database) throws -> Bool  // whether it is new
                    static func remove(_ messageId: String, in: Database) throws }
```
`GRDBMessageRepository` conforms to `OutgoingMessageStore`; the other two have a `GRDB…` struct each. `LocalStore` holds them.

**Schema decisions:** `message` gains `queued_at DOUBLE`, `tries INTEGER NOT NULL DEFAULT 0` and `queue_order INTEGER`
(null when not queued; a new or requeued message gets the highest plus 1, so the phone's clock cannot reorder the queue).
`pending_confirmation(message_id TEXT PRIMARY KEY, is_history INTEGER NOT NULL)`,
`unopened_message(message_id TEXT PRIMARY KEY, peer_sub TEXT, noticed_at DOUBLE, is_told INTEGER)`. Ids are stored in lower case in
both. Follow the existing `CREATE TABLE IF NOT EXISTS` style, adding columns only when missing, with a retention comment per
table. When `pending_confirmation` is first created, every stored message with `is_mine = 0` goes in as history, and
`sending` rows get their `queued_at` (`sent_at`) and `queue_order`.

- [ ] **Step 1: Write the failing tests.** Real GRDB, in memory:
  - `enqueue` twice, then `requeue` of a failed older message: `queued()` gives the three in that order, the last with `tries == 0` and `sentAt == queuedAt == now`.
  - `requeue` returns false for `sending`, `sent` and `rejected` rows and changes nothing.
  - `finish(.sent)` works from `sending` and `failed`; `finish(.failed)` and `finish(.rejected)` return false unless the row is `sending`.
  - `markTold` queues exactly those ids; `untold(from: "bob")` leaves out Carol's.
  - `DatabaseUpgradeTests`: build today's `message` table by SQL with 2 received, 1 `sending`, 1 `failed` and 1 `sent` row; open `LocalStore` twice; `pending(limit: 200)` gives the 2 received ids, `hasUnconfirmedHistory()` is true, and `queued()` gives the `sending` one. After `remove` and a third opening, nothing is pending.
- [ ] **Step 2: Run them.** Expected: they do not compile (`OutgoingMessageStore` not found).
- [ ] **Step 3: Implement.** `failInterruptedSends` stays until Task 7, which removes its call.
- [ ] **Step 4: Run them.** Expected: pass.

Commit: `feat(app): the database holds the outgoing queue and confirmations`

- [ ] **Last step: check and commit.** `swiftlint lint --strict` prints no violations and `./scripts/coverage.sh` ends with `PASS`. Commit as below.

### Task 2: Receiving in one transaction

**Agent:** `keel-ios:implementer`, loading `keel-ios:data-and-sync`, `keel-ios:auth-and-security`, `keel-ios:concurrency`, `keel-ios:testing`

**Files:**
- Create: `Cloak/Foundation/Encryption/TransactionKeyStore.swift`, `Conversation/MessageReceiver.swift`
- Modify: `Cloak/Foundation/Encryption/SignalKeyStore.swift`, `MessageCrypto.swift`, `Conversation/BacklogSync.swift`, `Conversation/ChatThreadViewModel.swift` (`receive`), `Cloak/AppGraph.swift`
- Test: `MessageReceiverTests`, and the existing `BacklogSyncTests`, `KeyChangeTrustTests`, `KeyChangeNoticeTests`

**Interfaces — consumes:** Task 1's `ConfirmationRows`, `UnopenedRows`. **Produces:**
```swift
struct ReceivedMessage: Sendable {   // from a MessageEnvelope or a BacklogMessage
    let messageId: String; let senderSub: String; let senderDeviceId: UInt32
    let type: SignalMessageType; let ciphertext: String          // base64
}
enum ReceiveOutcome: Equatable, Sendable { case saved(StoredMessage), alreadyStored, unopenable }
protocol MessageReceiving: Sendable {
    /// Throws only when this iPhone's store failed; nothing has changed then.
    func receive(_ message: ReceivedMessage) throws -> ReceiveOutcome
}
struct MessageReceiver: MessageReceiving   // init(crypto: MessageCrypto, database: DatabaseQueue, mySub: String, now:)

// MessageCrypting: decrypt(…) is replaced by
func open<T>(_ ciphertext: Data, type: SignalMessageType, from senderSub: String, deviceId: UInt32,
             saving: (Data, Database) throws -> T) throws -> T
```

**Decisions:**
- `TransactionKeyStore` implements libsignal's store protocols on one open `Database` connection. Move `SignalKeyStore`'s SQL into functions that take a connection and use them from both, so there is one copy. The trust rule for receiving is unchanged.
- `open` is `exclusively { database.write { … } }`: decrypt on a `TransactionKeyStore`, then call `saving`. Any error rolls everything back, the session included.
- `receive`: inside that lock and transaction, first look for the id. Stored: `ConfirmationRows.add`, `.alreadyStored`. Otherwise decrypt, save under `ConversationKey.of([mySub, senderSub])`, add the confirmation, remove an `unopened_message` row for the id.
- A `DatabaseError` or a closed database is a store failure and is thrown. Every other error (libsignal's, bad base64, malformed content) means `.unopenable`: in a second transaction `UnopenedRows.note`, and if the row was already told, `ConfirmationRows.add` again.
- `BacklogSync` takes a `MessageReceiving` in place of crypto and repository, advances past every outcome, and returns `.blocked` when `receive` throws. `BacklogSyncOutcome.skippedUndecryptable` goes: the count now comes from `UnopenedMessageStore`. Until Task 9 the list view model reads `untold(from: nil)` for its text and marks them told when it shows them.
- `saveRetrying` and the "won't be kept after you leave" error go.

- [ ] **Step 1: Write the failing tests** with real `Install`s (see `TestDoubles/Install.swift`) and the tags from the coverage table:
  - `secondCopy_isNotDecrypted`: receive twice; second is `.alreadyStored`, one row, the id pending.
  - `bothWaysAtOnce_decryptsOnce`: two concurrent tasks; one `.saved`, one `.alreadyStored`, nothing unopened.
  - `failedSave_messageStillOpensAfterwards` and `failedSave_queuesNoConfirmation`: a temporary SQL trigger `RAISE(ABORT)` on insert into `message`; `receive` throws, nothing pending or unopened; drop the trigger; the same ciphertext gives `.saved`. Run for a first (prekey) and a normal message.
  - `failedKeyRead_isNotUnopened`: rename the `session` table so that its read fails; `receive` throws; rename it back; `.saved`. This also proves that libsignal passes the store's own error through.
  - `unopenable_isNotedOnce`: a tampered ciphertext twice gives `.unopenable` twice, one `untold` entry and no confirmation.
- [ ] **Step 2: Run them.** Expected: they do not compile (`MessageReceiver` not found).
- [ ] **Step 3: Implement**, then move `BacklogSync` and `ChatThreadViewModel.receive` onto the receiver.
- [ ] **Step 4: Run** the four suites above. Expected: pass.

Commit: `feat(app): a received message is decrypted and saved in one step`

- [ ] **Last step: check and commit.** `swiftlint lint --strict` prints no violations and `./scripts/coverage.sh` ends with `PASS`. Commit as below.

### Task 3: Confirming saved messages

**Agent:** `keel-ios:implementer`, loading `keel-ios:api-and-errors`, `keel-ios:data-and-sync`, `keel-ios:testing`

**Files:**
- Create: `Cloak/Foundation/Network/SavedMessagesClient.swift`, `Cloak/Foundation/Network/Backoff.swift`, `Conversation/ConfirmationSender.swift`
- Modify: `Cloak/Foundation/Encryption/SignalKeyStore.swift` (`saveLocalIdentity`)
- Test: `SavedMessagesClientTests`, `BackoffTests`, `ConfirmationSenderTests`

**Interfaces — consumes:** `ConfirmationStore`, `AccessTokens.authorized`, `HTTPRunner`. **Produces:**
```swift
protocol SavedMessagesClient: Sendable { func confirm(_ messageIds: [String], deviceId: UInt32, accessToken: String) async throws }
struct HTTPSavedMessagesClient: SavedMessagesClient   // POST v1/messages/saved, 15 s timeout, logged as "messages.confirm"

struct Backoff: Sendable {                             // 1, 2, 4, 8, 16, 30, 30 … seconds
    init(jitter: @escaping @Sendable () -> Double)     // 0.8 … 1.0, multiplied in; tests pass { 1 }
    mutating func next() -> Duration
    mutating func reset()
}
@MainActor final class ConfirmationSender {
    init(store: any ConfirmationStore, client: any SavedMessagesClient, tokens: any AccessTokens, deviceId: UInt32,
         clock: any Clock<Duration>, backoff: Backoff)
    func connectionChanged(isOpen: Bool)               // sends only while open
    func wake()                                        // something was queued; waits 1 s to gather a batch
    func end()
}
```

**Decisions:** one request at a time, at most 200 ids, until nothing is pending. Success removes them. Status 400 is logged and
removes them too. Anything else keeps them and waits for the backoff. `saveLocalIdentity` deletes every `pending_confirmation` row
in its transaction when the stored key pair differs from the new one (or there was none), and keeps them when it is the same.

- [ ] **Step 1: Write the failing tests:** the client's body equals `feature4-saved-messages-request.json` for the fixture's values (compare decoded JSON); the backoff's first seven values; and in `ConfirmationSenderTests` the scenarios of the coverage table, plus `manyMessages_areConfirmedInBatches` (450 ids: 200, 200, 50), `status400_dropsTheBatch_andGoesOn` and `disconnected_sendsNothing`. `updatedInstall_confirmsItsHistoryOnce` starts from the upgraded database of Task 1.
- [ ] **Step 2: Run them.** Expected: they do not compile.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them.** Expected: pass.

Commit: `feat(app): confirm saved messages to the server`

- [ ] **Last step: check and commit.** `swiftlint lint --strict` prints no violations and `./scripts/coverage.sh` ends with `PASS`. Commit as below.

### Task 4: Fetching by itself, and the expiry time

**Agent:** `keel-ios:implementer`, loading `keel-ios:data-and-sync`, `keel-ios:api-and-errors`, `keel-ios:testing`

**Files:**
- Create: `Conversation/SyncScheduler.swift`, `Persistence/ExpiryStore.swift`
- Modify: `Conversation/MessageHistoryClient.swift` (`BacklogPage`), `Conversation/BacklogSync.swift`, `Cloak/AppGraph.swift` (`LocalStore`)
- Test: `SyncSchedulerTests`, `ExpiryStoreTests`, `MessageHistoryClientTests`, `BacklogSyncTests`

**Interfaces — consumes:** `Backoff`, `ConfirmationStore.hasUnconfirmedHistory`. **Produces:**
```swift
// BacklogPage gains: let messagesExpiredAt: Date?   (missing or null: nil)
protocol ExpiryStore: Sendable {
    /// Takes the time a completed fetch gave. isBaseline: this fetch began after the earlier history was confirmed.
    func note(_ expiredAt: Date?, isBaseline: Bool) throws
    func untold() throws -> Date?
    func markTold(_ expiredAt: Date) throws
}
@MainActor @Observable final class SyncScheduler {
    init(sync: any BacklogSyncing, clock: any Clock<Duration>, backoff: Backoff)
    private(set) var isFailing: Bool                   // the last fetch could not reach the server
    private(set) var isBlocked: Bool                   // the last fetch could not save
    var onSynced: (@MainActor (BacklogSyncResult) -> Void)?
    func connectionChanged(isOpen: Bool)               // open: now, and again after 4 s
    func syncNow() async                               // joins a running fetch
    func storeFailed()                                 // a live message could not be saved: fetch with backoff
    func end()
}
```

**Decisions:** `expiry(id INTEGER PRIMARY KEY CHECK (id = 1), told_at DOUBLE, latest_at DOUBLE, awaits_baseline INTEGER)`;
`awaits_baseline` is 1 only when the table is created in a database that holds received messages. While it is 1, `note` with
`isBaseline: false` does nothing, and with `true` stores the time (or none) as told and clears the flag. `untold()` gives
`latest_at` when it is later than `told_at`. `BacklogSync` reads `hasUnconfirmedHistory()` before its first request and calls
`note` after the last page. `.unreachable` and `.blocked` are repeated with the backoff while connected; `.completed` resets it.

- [ ] **Step 1: Write the failing tests:** the coverage table's, with `"2026-12-27T03:04:05Z"`, `"…05.678Z"` and `"…05.678901Z"` all read and a missing field giving nil; the contract fixture still decodes; `updatedInstall_takesTheFirstTimeAsTold` goes: history pending, fetch gives T1, nothing untold; history confirmed, fetch gives T1, nothing untold; fetch gives T2 later, T2 untold; `newInstall_firstTimeIsUntold`; `closed_stopsRepeating`; `blocked_isRepeated`.
- [ ] **Step 2: Run them.** Expected: they do not compile.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them.** Expected: pass.

Commit: `feat(app): fetch missed messages by itself and read the expiry time`

- [ ] **Last step: check and commit.** `swiftlint lint --strict` prints no violations and `./scripts/coverage.sh` ends with `PASS`. Commit as below.

### Task 5: One connection that comes back

**Agent:** `keel-ios:implementer`, loading `keel-ios:api-and-errors`, `keel-ios:concurrency`, `keel-ios:sdks-and-lifecycle`, `keel-ios:testing`

**Files:**
- Create: `Cloak/Foundation/Network/ServerConnection.swift`, `Cloak/Foundation/Network/NetworkReturn.swift` (protocol), `Cloak/Foundation/Network/PathMonitorNetworkReturn.swift`
- Modify: `Cloak/Foundation/Network/MessageTransport.swift`, `WebSocketMessageTransport.swift`, `scripts/coverage.sh` (exclude the path-monitor file, a platform edge)
- Test: `ServerConnectionTests`; extend `ScriptedTransport` with pings and server closes

**Interfaces — consumes:** `Backoff`, `AccessTokens.authorized`. **Produces:**
```swift
// MessageTransport gains: func ping() async throws        // returns when the pong has come
// WebSocketTransportError gains: case closedByServer      // a close frame other than going-away (1001) or restart (1012)
protocol NetworkReturn: Sendable { func returns() -> AsyncStream<Void> }   // a value each time the network comes back

enum ConnectionLoss: Equatable, Sendable { case closedByServer, lost }
@MainActor @Observable final class ServerConnection {
    enum State: Equatable { case closed, connecting, open }
    init(makeTransport: @escaping () -> any MessageTransport, tokens: any AccessTokens, network: any NetworkReturn,
         clock: any Clock<Duration>, backoff: Backoff)
    private(set) var state: State
    private(set) var hasBeenAwayLong: Bool              // started, and not open for 3 s
    var onOpen: (@MainActor () -> Void)?
    var onLoss: (@MainActor (ConnectionLoss) -> Void)?
    var onFrame: (@MainActor (InboundFrame) async -> Void)?
    func start()                                        // idempotent
    func stop()                                         // closes; start() opens again
    func end()                                          // closes for good
    func connectNow()                                   // skips the wait
    func signedInAgain()                                // connectNow, and an attempt in progress is made again if it fails
    func send(_ envelope: MessageEnvelope) async throws // throws notConnected unless open
    func check() async -> Bool                          // ping; no pong in 5 s ends the connection as .lost
}
```

**Decisions:** each attempt gets a new transport. `ChatConnection.openConnection`'s 401 and signed-in-again handling moves here.
The backoff resets once a connection has been open for 30 seconds, so a server that accepts and closes at once is not
hammered. Frames are handled one after another. Every other end of the stream is `.lost`. The real transport reads
`task.closeCode`; it stays excluded from coverage.

- [ ] **Step 1: Write the failing tests:** the coverage table's, plus `backoff_growsBetweenFailedAttempts`, `openedAndClosedAtOnce_keepsTheBackoff`, `serverClose_isReportedAsSuch`, `stop_connectsNoMore_untilStarted`, `end_isFinal`, `refused401_renewsOnce`, `pingEvery30Seconds`, `awayFor3Seconds_isLong` and `openAgain_isNotLong`.
- [ ] **Step 2: Run them.** Expected: they do not compile.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them.** Expected: pass.

Commit: `feat(app): one connection that comes back by itself`

- [ ] **Last step: check and commit.** `swiftlint lint --strict` prints no violations and `./scripts/coverage.sh` ends with `PASS`. Commit as below.

### Task 6: The outgoing queue

**Agent:** `keel-ios:implementer`, loading `keel-ios:data-and-sync`, `keel-ios:concurrency`, `keel-ios:auth-and-security`, `keel-ios:testing`

**Files:**
- Create: `Conversation/OutgoingQueue.swift`, `Conversation/OutgoingLane.swift` (one contact)
- Modify: `Conversation/SessionSetup.swift`, `Cloak/Foundation/Encryption/MessageContent.swift`, `Cloak/Foundation/Network/MessageTransport.swift` (`jsonText` without escaped slashes)
- Test: `OutgoingQueueTests`, `OutgoingRetryTests`, `MessageLengthTests`, and `KeyChangeResendTests` moved onto the queue with `ContactServer`

**Interfaces — consumes:** `OutgoingMessageStore`, `SessionSetup`, `BackgroundTime`; the connection through a seam so that tests need none. **Produces:**
```swift
@MainActor protocol ServerLink: AnyObject {            // ServerConnection conforms
    func send(_ envelope: MessageEnvelope) async throws
    func check() async -> Bool
}
enum OutgoingState: Equatable, Sendable { case waiting, sending, sent, notSent(canTryAgain: Bool) }

@MainActor final class OutgoingQueue {
    struct Services { let mySub: String; let myDeviceId: UInt32; let store: any OutgoingMessageStore
                      let crypto: any MessageCrypting; let link: any ServerLink; let background: any BackgroundTime
                      let makeSession: (ResolvedRecipient) -> SessionSetup }
    init(services: Services, clock: any Clock<Duration>, now: @escaping () -> Date)
    var onState: (@MainActor (_ messageId: String, _ peerSub: String, OutgoingState) -> Void)?
    var onKeysReplaced: (@MainActor (_ peerSub: String) -> Void)?
    func resume() throws                                // reads the store; at launch and whenever the app comes to the front
    func add(_ text: String, to recipient: ResolvedRecipient) throws -> StoredMessage
    func tryAgain(_ messageId: String) throws
    func state(of messageId: String) -> OutgoingState?  // nil when it is not queued
    func connectionOpened()
    func connectionLost(_ loss: ConnectionLoss)
    func handle(_ receipt: MessageReceipt)
    func finishTries() async                            // starts none, returns when the messages being tried have an answer
    func end()                                          // sign-out: nothing more is sent or written
}
extension MessageContent { static let maximumSize = 40_000; var isTooLong: Bool { get } }   // serialized().count > maximumSize
```

**A lane's rules**, for the first message of its contact:
1. No connection: `waiting`. Older than 24 hours by `now()`: `failed`. Too long: `rejected`.
2. A try: ensure the session, encrypt, send, wait up to 10 s for the receipt. The state is `sending` from the first try to the result while connected.
3. `accepted`: `sent`, whatever is stored, also for messages no longer in the queue. `rejected` or an unknown outcome: `rejected`.
4. `recipientKeysChanged`: if the stored key is already another than the message was made for, encrypt and send again; otherwise fetch the keys, replace the session and send again. One refusal after a fetch: `failed`. Neither counts as a try. `IdentityKeyMismatchError` is handled as a refusal.
5. Failed tries, counted with `recordTry`: a missed receipt when `check()` is true; `.closedByServer` with the message unanswered; a failed key fetch or encryption while connected. A missed receipt with `check()` false, and `.lost`, count nothing.
6. After failure n (1 to 4) the next try starts 10, 12, 16, 22 s after the last one started. After the fifth: `failed`, and the lane goes on with the next message.
7. Any queued message, not only the first, becomes `failed` at 24 hours: one timer for the earliest deadline, and `resume()`.

`KeyChangeRecovery`, `ReceiptTracker`, `SendQueue` and `UnfinishedMessages` are still used by `ChatConnection` until Task 7.

- [ ] **Step 1: Write the failing tests:** the coverage table's, plus `tryAgainTwice_queuesOnce`, `clockMoved_losesNothing` (forward 25 hours: `notSent(canTryAgain: true)`, and `tryAgain` sends it; back 25 hours: still sent once connected), `tooLongStoredText_isRejected`, `storeWriteFails_onAdd_throws`. In `fifthFailure_…` the tries start at 0, 10, 22, 38 and 60 s of the manual clock.
- [ ] **Step 2:** `MessageLengthTests` with real `Install`s: content of exactly 40,000 bytes, three times (Latin letters, quotes and line breaks, emoji), first message to a new contact with a 255-character `toSub`: `jsonText().utf8.count <= 65_536`. If it does not fit, stop and report: the limit is the design's.
- [ ] **Step 3: Run them.** Expected: they do not compile.
- [ ] **Step 4: Implement.**
- [ ] **Step 5: Run them.** Expected: pass.

Commit: `feat(app): a saved queue that tries again`

- [ ] **Last step: check and commit.** `swiftlint lint --strict` prints no violations and `./scripts/coverage.sh` ends with `PASS`. Commit as below.

### Task 7: Swap the new parts in

**Agent:** `keel-ios:implementer`, loading `keel-ios:architecture`, `keel-ios:concurrency`, `keel-ios:sdks-and-lifecycle`, `keel-ios:testing`

**Files:**
- Create: `Conversation/Messaging.swift`, `Conversation/MessageEvents.swift`
- Modify: `Cloak/AppGraph.swift`, `Cloak/CloakApp.swift`, `Cloak/RootView.swift`, `Cloak/SignOut.swift`, `Conversation/ChatThreadViewModel.swift`, `ChatThreadView.swift`, `Conversations/ConversationListViewModel.swift`, `ConversationListView.swift`
- Delete: `Conversation/ChatConnection.swift`, `ChatConnections.swift`, `SendQueue.swift`, `UnfinishedMessages.swift`, `ReceiptTracker.swift`, `KeyChangeRecovery.swift`, their tests and doubles, and `failInterruptedSends`
- Test: `MessagingTests`, `ConversationListLiveTests`; adapt `ChatThreadViewModel…Tests`, `ConversationListViewModelTests`, `SignOut…Tests`, `SignedInAgain…Tests`, `KeyChangeNoticeTests`

**Interfaces — consumes:** everything produced by Tasks 2 to 6. **Produces:**
```swift
enum MessageEvent: Equatable, Sendable {
    case received(StoredMessage), outgoing(messageId: String, peerSub: String, OutgoingState)
    case unopened(peerSub: String), keysChanged(peerSub: String), synced(BacklogSyncResult)
}
@MainActor final class MessageEvents {                  // holds observers weakly
    func observe(_ owner: AnyObject, _ handler: @escaping @MainActor (MessageEvent) -> Void)
    func post(_ event: MessageEvent)
}
@MainActor final class Messaging {                      // replaces ChatConnections in MessagingGraph
    init(connection: ServerConnection, queue: OutgoingQueue, receiver: any MessageReceiving, sync: SyncScheduler,
         confirmations: ConfirmationSender, events: MessageEvents)
    let events: MessageEvents
    var showsConnecting: Bool { get }                   // connection.hasBeenAwayLong, or sync failing for 3 s
    func enterForeground()                              // resume the queue, start or connectNow
    func enterBackground() async                        // in background time: finishTries, then stop
    func signedInAgain()
    func refresh() async                                // the pull: connectNow, or syncNow when open
    func end()
}
```

**Decisions:** a live message goes to `receiver.receive`; when it throws, `sync.storeFailed()`. Saved: post `.received` and wake the
confirmations. `RootView` passes `scenePhase` on (`.active` and `.background` only). `SignOut.endConnections` calls `Messaging.end()`,
which writes nothing. A chat observes the events before it reads its history, with no suspension in between. The chat's text
field keeps its text when `add` throws. The chat no longer has `start()`, `restartCount` or connection errors, and the list no
longer has "Pull down or reopen to retry". New chats' and the list's rows for `sending` messages take their label from `queue.state(of:)`.

- [ ] **Step 1: Write the failing tests:** the coverage table's, plus `messageDuringOpening_showsOnce`, `signOut_stopsEverything` (messages waiting, a reconnect due and a confirmation unanswered: afterwards no new transport, request or stored row), `endedSignIn_messagesStayWaiting` and `liveSaveFails_isFetchedAgain`.
- [ ] **Step 2: Run them.** Expected: they do not compile.
- [ ] **Step 3: Implement the swap, then delete the old files.** `rg -n "ChatConnection|UnfinishedMessages|ReceiptTracker|KeyChangeRecovery|failInterruptedSends" Cloak CloakTests` finds nothing.
- [ ] **Step 4: Run the whole suite.** Expected: pass.

Commit: `feat(app): the whole app shares one connection and queue`

- [ ] **Last step: check and commit.** `swiftlint lint --strict` prints no violations and `./scripts/coverage.sh` ends with `PASS`. Commit as below.

### Task 8: The chat screen

**Agent:** `keel-ios:implementer`, loading `keel-ios:screens-and-design-system`, `keel-ios:accessibility-and-localization`, `keel-ios:testing`

**Files:**
- Modify: `Conversation/ChatThreadView.swift`, `ChatThreadViewModel.swift`, `ChatTimeline.swift`, `docs/DESIGN_SYSTEM.md` (status table)
- Create: `Conversation/Composer.swift`, `Cloak/Foundation/UI/ConnectingLineView.swift`
- Test: `ComposerTests`, `ConnectingLineTests`, `ChatTimelineTests`, `ChatScreenTests` (hosted in `TestWindow`)

**Interfaces — consumes:** `Messaging.showsConnecting`, `OutgoingQueue.tryAgain`, `MessageContent.isTooLong`. **Produces:**
```swift
@MainActor @Observable final class Composer {
    var draft: String
    var canSend: Bool { get }                           // not blank and not too long
    var notice: LocalizedStringResource? { get }        // the too-long line
}
```
`ChatBubble.status` becomes `state: OutgoingState?` (nil for received).

**Decisions:** `waiting`, `notSent` show on every such message; `sending` and `sent` on the latest outgoing one only, as today. "Try
again" is a button under the bubble, at least 44 × 44 pt, labelled "Try again, " and the message's text for VoiceOver. After it, the message
moves to the end and the chat scrolls there. `ConnectingLineView` sits above the compose bar, in secondary text colour, and is
announced once by VoiceOver.

- [ ] **Step 1: Write the failing tests:** the coverage table's; at exactly 40,000 bytes `canSend` is true and at 40,001 false, also with emoji; a timeline with two waiting, one not sent and two sent messages labels the first three and the latest sent one; `rejected_hasNoTryAgain`; `tryAgain_isAButtonOf44Points`.
- [ ] **Step 2: Run them.** Expected: they fail or do not compile.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them.** Expected: pass.

Commit: `feat(app): the chat shows waiting and unsent messages`

- [ ] **Last step: check and commit.** `swiftlint lint --strict` prints no violations and `./scripts/coverage.sh` ends with `PASS`. Commit as below.

### Task 9: The conversation list and its notices

**Agent:** `keel-ios:implementer`, loading `keel-ios:screens-and-design-system`, `keel-ios:accessibility-and-localization`, `keel-ios:testing`

**Files:**
- Modify: `Conversations/ConversationListView.swift`, `ConversationListViewModel.swift`, `Conversation/ChatThreadViewModel.swift`, `ChatThreadView.swift`, `Cloak/RootView.swift`
- Test: `UnopenedNoticeTests`, `ExpiryNoticeTests`, `ConversationListViewModelTests`

**Interfaces — consumes:** `UnopenedMessageStore`, `ExpiryStore`, `SyncScheduler.isBlocked`, `MessageEvents`. **Produces:** on both view models
```swift
func screenChanged(isInFront: Bool)   // visible, app active, unlocked and not under the sign-in screen
```
`RootView` works out the app's part (`!model.hidesContent && !model.showsSignIn`) and passes it down; each view adds its own appearing and disappearing.

**Decisions:** a notice is told (`markTold`, then `ConfirmationSender.wake()`) when it is in the view model's state while
`isInFront`, whichever comes second. It then stays until the screen is left. The list counts `untold(from: nil)`, the chat
`untold(from: its contact)`; the count's words stay as they are today. The list shows, when they apply, the expiry notice, the earlier-messages
notice, the unopened count, the saving failure and `ConnectingLineView`. A row whose latest message is `failed` or
`rejected` shows `exclamationmark.circle.fill` and "Not sent: " before the text. `deleteNoticed(before:)` runs once per launch with 30 days.

- [ ] **Step 1: Write the failing tests:** the coverage table's, plus `toldInTheChat_isNotRepeatedInTheList`, `noticeStaysUntilTheScreenIsLeft`, `signInScreenOnTop_doesNotCountAsTold` and `failedMessageThenSentOne_rowIsNotMarked`.
- [ ] **Step 2: Run them.** Expected: they fail or do not compile.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them.** Expected: pass.

Commit: `feat(app): the list marks unsent messages and tells of lost ones`

- [ ] **Last step: check and commit.** `swiftlint lint --strict` prints no violations and `./scripts/coverage.sh` ends with `PASS`. Commit as below.

### Task 10: Documents and acceptance

**Agent:** `keel-ios:implementer`, loading `keel-ios:tooling-and-release`

**Files:**
- Modify: `README.md` (chat thread, conversation list, sign-out step 3, history and sync: the per-chat connection, the 10-second failure, "Reopen the conversation" and the claim that the live path already skips a stored id all go), `CLAUDE.md` ("Decrypt once, persist immediately" becomes the single transaction; only that bullet), `../docs/ENCRYPTION.md` where it describes sending again or receiving

- [ ] **Step 1: Update the documents.** `rg -n -i "reopen the conversation|failInterruptedSends|ChatConnection|shows as failed" README.md CLAUDE.md ../docs/ENCRYPTION.md` finds nothing.
- [ ] **Step 2: Prepare the acceptance** in the design's Testing section for the user: Alice on the iPhone 17 Pro Max simulator, Bob on the iPhone 17 Pro. List each step with what should be seen. The user runs it, or asks the controller to; the server's table is checked with `SELECT count(*) FROM encrypted_message`.

Commit: `docs(app): one connection, the queue and confirmations`

- [ ] **Last step: check and commit.** `swiftlint lint --strict` prints no violations and `./scripts/coverage.sh` ends with `PASS`. Commit as below.

### Task 11: Messages wait while the server cannot store them

Added on 2026-12-30 after the final review; design 1.1, contract 1.7.

**Agents:** `keel-spring-boot:implementer` for `server/`, loading `keel-spring-boot:testing` and `keel-spring-boot:resilience`; then
`keel-ios:implementer` for `app/`, loading `keel-ios:testing` and `keel-ios:api-and-errors`

**Files:**
- Server, modify: `MessageWebSocketHandler.java`, `server/README.md`; test: `MessageWebSocketHandlerTest`, `DatabaseOutageIntegrationTest`, `MessageReceiptIntegrationTest`
- App, modify: `Cloak/Foundation/Network/MessageTransport.swift` (`WebSocketTransportError.init?(closeCode:)`), `README.md`; test: `OutgoingRetryTests`, `ServerConnectionTests`, the close-code test, `SessionAgeTests` (tag)

- [ ] **Step 1: Server, failing tests.** With the database unreachable, a valid frame closes the connection with 4503 and gets no receipt. A fault that does not pass by itself (a missing right on the table) still closes with 1011. The answered frames before it keep their receipts.
- [ ] **Step 2: Server.** Close with a private status, 4503 (URLSession reports 1013 as 1005) when checking or storing fails for a reason that may pass: the database cannot be reached, no connection is free, a timeout, or Spring's other transient or recoverable data access errors. The exception is still logged and recorded on the observation as today, without the `sub` or content.
- [ ] **Step 3: Server, from the review.** `framesSentWithoutWaiting_areAnsweredInTheirOrder` also waits for the deliveries to Bob. A unit test shows that when a receipt cannot be sent, the session is closed and nothing later is sent on it.
- [ ] **Step 4: App, failing tests.** `serverCannotStore_messageWaits_andUsesNoTry`: closed with 4503 more than 5 times, the message is still waiting with all its tries, and is sent once the server answers. Reconnecting waits 1, 2, 4, 8, 16 and 30 seconds and does not start again at 1 while each connection is short.
- [ ] **Step 5: App.** Code 4503 counts as lost.
- [ ] **Step 6: Check and commit** each part: `./gradlew check`; `swiftlint lint --strict` and `./scripts/coverage.sh`.

Commits: `feat(server): say when a message cannot be stored for now`, `feat(app): wait while the server cannot store messages`

### Task 12: Keys during an outage, and the points of review round 2

Added on 2026-12-30; design 1.2, contract `slice2-prekey-bundle.md` 1.1. Completes Task 11.

**Agents:** `keel-spring-boot:implementer` for `server/` and `queue/CLAUDE.md`, loading `keel-spring-boot:api-and-errors` and
`keel-spring-boot:testing`; `keel-ios:implementer` for `app/`, loading `keel-ios:api-and-errors` and `keel-ios:testing`

- [ ] **Step 1: Server.** Every REST answer to a failure that `DeliveryOutages` calls an outage is 503 `DEPENDENCY_UNAVAILABLE` in the standard envelope, logged without a stack trace, SQL, `sub` or key; any other failure stays as it is. Tests on real infrastructure: `GET /v1/keys/{sub}` with the database stopped gives 503 and works again afterwards; a missing right still gives 500.
- [ ] **Step 2: Server documents.** `server/README.md` (the error table, and that a record also waits on a lock or statement timeout, a deadlock or a serialization failure) and `queue/CLAUDE.md` about lines 79 and 80 (the same).
- [ ] **Step 3: App.** `OutgoingRetryTests.keysUnavailableForNow_messageWaits_andUsesNoTry`: a first message and one after changed keys, 503 more than 5 times, waits 1, 2, 4, 8, 16, 30 seconds, "Waiting to send" in between, then sent with all its tries left; a 500 still counts as a try; the 24 hours still end it; other contacts do not wait.
- [ ] **Step 4: App, from the review.** When the network returns and the check of the open connection fails, connect at once instead of after the backoff. The tests' queues close their databases when a test ends.
- [ ] **Step 5: Check and commit** each part: `./gradlew check`; `swiftlint lint --strict`, `./scripts/coverage.sh`, `keel-specs coverage`.

Commits: `feat(server): answer 503 while the database cannot answer`, `feat(app): wait for keys during an outage`
