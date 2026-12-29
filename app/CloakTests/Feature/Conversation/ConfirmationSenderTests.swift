import Foundation
import GRDB
import LibSignalClient
import Testing
@testable import Cloak

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ConfirmationSenderTests {
    private let phone: ReceivingPhone
    private let server = FakeSavedMessagesClient()
    private let clock = ManualClock()

    init() throws {
        phone = try ReceivingPhone()
    }

    private func sender(
        _ store: any ConfirmationStore, tokens: any AccessTokens = FakeAccessTokens()
    ) -> ConfirmationSender {
        ConfirmationSender(
            store: store, client: server, tokens: tokens, deviceId: 3, clock: clock,
            backoff: Backoff(jitter: { 1 }))
    }

    private func queue(_ count: Int) throws -> [String] {
        let ids = (1...count).map { "message-\($0)" }
        try phone.alice.database.write { conn in
            for id in ids { try ConfirmationRows.add(id, in: conn) }
        }
        return ids
    }

    private func add(_ id: String) throws {
        try phone.alice.database.write { try ConfirmationRows.add(id, in: $0) }
    }

    /// As registering the device again with a new identity key does.
    private func saveNewIdentity() throws {
        try SignalKeyStore(database: phone.alice.database, identity: .generate(), registrationId: 8)
            .saveLocalIdentity()
    }

    private func pending() throws -> [String] { try phone.confirmations.pendingIds(limit: 1000) }

    /// Lets the sender's next wait begin, then lets its time pass.
    private func pass(_ duration: Duration, wait number: Int) async {
        await clock.sleeps.wait(for: number)
        clock.advance(by: duration)
    }

    @Test("spec:message-history/saved-message-is-confirmed")
    func savedMessage_isConfirmed() async throws {
        let store = WatchedConfirmationStore(phone.confirmations)
        let sender = sender(store)
        sender.connectionChanged(isOpen: true)
        await store.emptied.wait(for: 1)

        try phone.expectSaved(try phone.bobWrites("hi"), "hi")
        sender.wake()
        await clock.sleeps.wait(for: 1)
        clock.advance(by: .milliseconds(999))
        #expect(server.requests.isEmpty)
        clock.advance(by: .milliseconds(1))
        await store.emptied.wait(for: 2)

        #expect(server.requests == [["m1"]])
        #expect(server.deviceIds == [3])
        #expect(try pending().isEmpty)
    }

    @Test("spec:message-history/repeated-copy-is-confirmed")
    func repeatedCopy_isConfirmedAgain() async throws {
        let store = WatchedConfirmationStore(phone.confirmations)
        let sender = sender(store)
        let message = try phone.bobWrites("hi")
        try phone.expectSaved(message, "hi")
        sender.connectionChanged(isOpen: true)
        await store.emptied.wait(for: 1)

        #expect(try phone.receiver.receive(message) == .alreadyStored)
        sender.wake()
        await pass(.seconds(1), wait: 1)
        await store.emptied.wait(for: 2)

        #expect(server.requests == [["m1"], ["m1"]])
    }

    /// The server may have taken the repeated copy in after it handled the request, so its answer does not cover it.
    @Test("spec:message-history/repeated-copy-is-confirmed", arguments: [false, true])
    func repeatedCopyWhileARequestIsOut_isConfirmedAfterItsAnswer(isRefused: Bool) async throws {
        let message = try phone.bobWrites("hi")
        try phone.expectSaved(message, "hi")
        let refusal = HTTPStatusError(status: 400, codes: ["INVALID_REQUEST"], traceId: "t")
        if isRefused { server.failNext(with: refusal) }
        server.holdNext()
        let store = WatchedConfirmationStore(phone.confirmations)
        sender(store).connectionChanged(isOpen: true)
        await server.calls.wait(for: 1)

        #expect(try phone.receiver.receive(message) == .alreadyStored)
        server.answer()
        await store.emptied.wait(for: 1)

        #expect(server.requests == [["m1"], ["m1"]])
        #expect(try pending().isEmpty)
    }

    @Test("spec:message-history/failed-confirmation-is-repeated")
    func unansweredConfirmation_isRepeated_alsoAfterRelaunch() async throws {
        let ids = try queue(2)
        server.failNext(with: URLError(.timedOut))
        server.failNext(with: HTTPStatusError(status: 503, codes: [], traceId: nil))
        let first = sender(phone.confirmations)

        first.connectionChanged(isOpen: true)
        await pass(.seconds(1), wait: 1)
        await server.calls.wait(for: 2)
        #expect(server.requests == [ids, ids])
        // The app is closed before the next try.
        await clock.sleeps.wait(for: 2)
        first.end()

        let store = WatchedConfirmationStore(phone.confirmations)
        sender(store).connectionChanged(isOpen: true)
        await store.emptied.wait(for: 1)

        #expect(server.requests == [ids, ids, ids])
        #expect(try pending().isEmpty)
    }

    @Test func failuresWaitLonger_untilOneSucceeds() async throws {
        _ = try queue(1)
        for _ in 1...2 { server.failNext(with: URLError(.timedOut)) }
        let store = WatchedConfirmationStore(phone.confirmations)
        let sender = sender(store)

        sender.connectionChanged(isOpen: true)
        await pass(.seconds(1), wait: 1)
        await clock.sleeps.wait(for: 2)
        clock.advance(by: .seconds(1))
        #expect(clock.sleeping == 1)
        clock.advance(by: .seconds(1))
        await store.emptied.wait(for: 1)

        server.failNext(with: URLError(.timedOut))
        _ = try queue(1)
        sender.wake()
        await pass(.seconds(1), wait: 3)
        await pass(.seconds(1), wait: 4)
        await store.emptied.wait(for: 2)

        #expect(server.requests.count == 5)
    }

    @Test("spec:message-history/new-keys-drop-confirmations")
    func newIdentity_dropsConfirmations() async throws {
        _ = try queue(2)
        server.failNext(with: URLError(.timedOut))
        let store = WatchedConfirmationStore(phone.confirmations)
        sender(store).connectionChanged(isOpen: true)
        await clock.sleeps.wait(for: 1)

        try saveNewIdentity()
        clock.advance(by: .seconds(1))
        await store.emptied.wait(for: 1)

        #expect(server.requests.count == 1)
        #expect(try pending().isEmpty)
    }

    @Test func sameIdentitySavedAgain_keepsConfirmations() throws {
        let ids = try queue(2)

        try phone.alice.store.saveLocalIdentity()

        #expect(try pending() == ids)
    }

    @Test func firstIdentity_dropsWhatWasQueuedWithoutOne() throws {
        let database = try Install.openDatabase()
        let local = try LocalStore(database: database)
        try database.write { try ConfirmationRows.add("m1", in: $0) }

        try SignalKeyStore(database: database, identity: .generate(), registrationId: 8).saveLocalIdentity()

        #expect(try local.confirmations.pending(limit: 200).isEmpty)
    }

    @Test("spec:message-history/earlier-history-is-confirmed-once")
    func updatedInstall_confirmsItsHistoryOnce() async throws {
        let database = try DatabaseUpgradeTests.databaseFromTheEarlierVersion()
        let store = WatchedConfirmationStore(try LocalStore(database: database).confirmations)

        sender(store).connectionChanged(isOpen: true)
        await store.emptied.wait(for: 1)
        let relaunched = WatchedConfirmationStore(try LocalStore(database: database).confirmations)
        sender(relaunched).connectionChanged(isOpen: true)
        await relaunched.emptied.wait(for: 1)

        #expect(server.requests == [["received-1", "received-2"]])
    }

    @Test func manyMessages_areConfirmedInBatches() async throws {
        let ids = try queue(450)
        let store = WatchedConfirmationStore(phone.confirmations)

        sender(store).connectionChanged(isOpen: true)
        await store.emptied.wait(for: 1)

        #expect(server.requests.map(\.count) == [200, 200, 50])
        #expect(server.requests.flatMap { $0 } == ids)
    }

    @Test func status400_dropsTheBatch_andGoesOn() async throws {
        let ids = try queue(250)
        server.failNext(with: HTTPStatusError(status: 400, codes: ["INVALID_REQUEST"], traceId: "t"))
        let store = WatchedConfirmationStore(phone.confirmations)

        sender(store).connectionChanged(isOpen: true)
        await store.emptied.wait(for: 1)

        #expect(server.requests == [Array(ids.prefix(200)), Array(ids.suffix(50))])
        #expect(try pending().isEmpty)
        #expect(clock.sleeping == 0)
    }

    @Test func disconnected_sendsNothing() async throws {
        let ids = try queue(1)
        let sender = sender(phone.confirmations)

        sender.wake()
        await settle()

        #expect(clock.sleeping == 0)
        #expect(server.requests.isEmpty)
        #expect(try pending() == ids)
    }

    @Test func connectionLostWhileWaiting_sendsNothingUntilOpenAgain() async throws {
        let ids = try queue(1)
        server.failNext(with: URLError(.networkConnectionLost))
        let store = WatchedConfirmationStore(phone.confirmations)
        let sender = sender(store)
        sender.connectionChanged(isOpen: true)
        await clock.sleeps.wait(for: 1)

        sender.connectionChanged(isOpen: false)
        sender.wake()
        clock.advance(by: .seconds(30))
        await settle()
        #expect(server.requests == [ids])

        sender.connectionChanged(isOpen: true)
        await store.emptied.wait(for: 1)

        #expect(server.requests == [ids, ids])
    }
}

/// What can change while a request is on its way, or about to be.
extension ConfirmationSenderTests {
    /// The replacement copy has the same id, and the answer to the request made before the change says nothing of it.
    @Test func newIdentityWhileARequestIsOut_theSameIdQueuedAgain_isStillSent() async throws {
        try add("m1")
        server.holdNext()
        let store = WatchedConfirmationStore(phone.confirmations)
        sender(store).connectionChanged(isOpen: true)
        await server.calls.wait(for: 1)

        try saveNewIdentity()
        try add("m1")
        server.answer()
        await store.emptied.wait(for: 1)

        #expect(server.requests == [["m1"], ["m1"]])
        #expect(try pending().isEmpty)
    }

    @Test func newIdentityWhileTheTokenIsRenewed_theOldIdsAreNotSentAgain() async throws {
        let ids = try queue(2)
        server.failNext(with: HTTPStatusError(status: 401, codes: [], traceId: nil))
        let tokens = HeldRenewal()
        let store = WatchedConfirmationStore(phone.confirmations)
        sender(store, tokens: tokens).connectionChanged(isOpen: true)
        await tokens.renewals.wait(for: 1)

        try saveNewIdentity()
        try add("later")
        tokens.release()
        await store.emptied.wait(for: 1)

        #expect(server.requests == [ids, ["later"]])
        #expect(clock.sleeping == 0)
    }

    @Test func connectionClosedWhileTheTokenIsRenewed_sendsNothingUntilOpenAgain() async throws {
        let ids = try queue(1)
        server.failNext(with: HTTPStatusError(status: 401, codes: [], traceId: nil))
        let tokens = HeldRenewal()
        let store = WatchedConfirmationStore(phone.confirmations)
        let sender = sender(store, tokens: tokens)
        sender.connectionChanged(isOpen: true)
        await tokens.renewals.wait(for: 1)
        let run = try #require(sender.run)

        sender.connectionChanged(isOpen: false)
        tokens.release()
        await run.value
        #expect(server.requests == [ids])
        #expect(try pending() == ids)

        sender.connectionChanged(isOpen: true)
        await store.emptied.wait(for: 1)

        #expect(server.requests == [ids, ids])
    }

    @Test func endedWhileTheTokenIsRenewed_sendsNothingMore() async throws {
        let ids = try queue(1)
        server.failNext(with: HTTPStatusError(status: 401, codes: [], traceId: nil))
        let tokens = HeldRenewal()
        let sender = sender(phone.confirmations, tokens: tokens)
        sender.connectionChanged(isOpen: true)
        await tokens.renewals.wait(for: 1)
        let run = try #require(sender.run)

        sender.end()
        tokens.release()
        await run.value

        #expect(server.requests == [ids])
        #expect(try pending() == ids)
    }

    @Test func checkBeforeSendingFails_nothingIsSent_andItIsRepeated() async throws {
        let ids = try queue(1)
        let store = WatchedConfirmationStore(phone.confirmations)
        store.nextCheckFailure = DatabaseError(resultCode: .SQLITE_IOERR)
        sender(store).connectionChanged(isOpen: true)
        await clock.sleeps.wait(for: 1)
        #expect(server.requests.isEmpty)

        clock.advance(by: .seconds(1))
        await store.emptied.wait(for: 1)

        #expect(server.requests == [ids])
    }

    @Test func queuedWhileARequestIsOut_isSentAfterItsAnswer() async throws {
        _ = try queue(1)
        server.holdNext()
        let store = WatchedConfirmationStore(phone.confirmations)
        let sender = sender(store)
        sender.connectionChanged(isOpen: true)
        await server.calls.wait(for: 1)

        try add("later")
        sender.wake()
        sender.connectionChanged(isOpen: false)
        sender.connectionChanged(isOpen: true)
        await settle()
        #expect(server.requests.count == 1)

        server.answer()
        await store.emptied.wait(for: 1)

        #expect(server.requests == [["message-1"], ["later"]])
    }

    @Test func ended_whileARequestIsOut_changesAndSendsNothingMore() async throws {
        let ids = try queue(1)
        server.holdNext()
        let sender = sender(phone.confirmations)
        sender.connectionChanged(isOpen: true)
        await server.calls.wait(for: 1)

        let run = try #require(sender.run)

        sender.end()
        server.answer()
        sender.wake()
        sender.connectionChanged(isOpen: false)
        sender.connectionChanged(isOpen: true)
        await run.value

        #expect(server.requests == [ids])
        #expect(try pending() == ids)
    }
}
