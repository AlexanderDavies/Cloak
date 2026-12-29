import Foundation
import OSLog
import Testing
@testable import Cloak

/// Messages the server refuses because Bob has new keys. Real libsignal stores for Alice and Bob; the server compares
/// keys as the real one does.
@Suite(.timeLimit(.minutes(1))) @MainActor struct KeyChangeResendTests {
    @Test("spec:messaging/refused-message-is-sent-again")
    func refused_isSentAgainWithNewKeys() async throws {
        let chat = try KeyChangeQueue()
        let bob = try chat.bobReinstalls()

        let id = try chat.test.add("m1")
        await chat.test.wait(for: "m1 sent")

        #expect(chat.test.link.sent.map(\.messageId) == [id, id])
        #expect(chat.test.link.sent.last?.toIdentityKey == bob.identityKey.base64EncodedString())
        #expect(chat.test.reports == ["m1 sending", "m1 sent"])
        #expect(chat.test.status(id) == .sent)
        #expect(chat.test.keysReplaced == ["bob"])

        try chat.test.add("m2")
        await chat.test.wait(for: "m2 sent")
        #expect(try chat.server.openStored() == ["m1", "m2"])
        #expect(chat.server.fetches.count == 1)
        #expect(try chat.alice.store.changes(peerSub: "bob").count == 1)
    }

    @Test("spec:messaging/several-waiting-messages-keep-their-order")
    func severalWaiting_fetchKeysOnce_andKeepOrder() async throws {
        let chat = try KeyChangeQueue()
        chat.test.queue.connectionLost(.lost)
        try chat.bobReinstalls()
        let ids = try ["m1", "m2", "m3"].map { try chat.test.add($0) }

        chat.test.queue.connectionOpened()
        await chat.test.wait(for: "m3 sent")

        #expect(chat.test.link.sent.map(\.messageId) == [ids[0]] + ids)
        #expect(chat.server.fetches.count == 1)
        #expect(try chat.server.openStored() == ["m1", "m2", "m3"])
    }

    @Test func messageTypedDuringTheFetch_goesOutLast() async throws {
        let chat = try KeyChangeQueue()
        try chat.bobReinstalls()
        chat.server.holdsFetches = true
        try chat.test.add("m1")
        await chat.server.fetches.wait(for: 1)

        try chat.test.add("m2")
        #expect(chat.test.link.writes.count == 1)
        chat.server.releaseFetch()
        await chat.test.wait(for: "m2 sent")

        #expect(try chat.server.openStored() == ["m1", "m2"])
        #expect(chat.server.fetches.count == 1)
    }

    // MARK: - Limits

    @Test("spec:messaging/second-refusal-fails-the-message")
    func secondRefusal_isNotSent() async throws {
        let chat = try KeyChangeQueue()
        try chat.bobReinstalls()
        chat.server.refusesEverything = true

        let id = try chat.test.add("m1")
        await chat.test.wait(for: "m1 failed")

        #expect(chat.test.link.writes.count == 2)
        #expect(chat.server.fetches.count == 1)
        #expect(chat.test.status(id) == .failed)
        #expect(chat.test.queue.currentTry(to: "bob") == nil)

        // By hand it has a fetch of its own again.
        chat.server.refusesEverything = false
        try chat.bobReinstalls()
        try chat.test.queue.tryAgain(id)
        await chat.test.wait(for: "m1 sent")
        #expect(chat.server.fetches.count == 2)
    }

    @Test func refusals_areNoTries() async throws {
        let chat = try KeyChangeQueue()
        try chat.bobReinstalls()
        chat.server.holdsFetches = true
        let id = try chat.test.add("m1")
        await chat.server.fetches.wait(for: 1)
        #expect(try chat.test.tries(id) == 0)

        chat.server.withholdsReceipts = true
        chat.server.releaseFetch()
        await chat.test.link.writes.wait(for: 2)
        await chat.test.waitUntilAsleep()
        #expect(try chat.test.tries(id) == 0)
    }

    /// The refusal ends the first wait, however late it comes.
    @Test func sentAgain_hasItsOwn10Seconds() async throws {
        let chat = try KeyChangeQueue()
        try chat.bobReinstalls()
        _ = try await chat.addWithoutReceipt("m1")
        chat.test.clock.advance(by: .seconds(9))

        chat.server.withholdsReceipts = true
        chat.giveReceipts()
        await chat.test.link.writes.wait(for: 2)
        await settle()
        await chat.test.waitUntilAsleep()
        chat.test.clock.advance(by: .milliseconds(9_999))
        await settle()
        #expect(chat.test.link.checks.isEmpty)

        chat.test.clock.advance(by: .milliseconds(1))
        await chat.test.link.checks.wait(for: 1)
        #expect(chat.test.link.writes.count == 2)
        chat.test.queue.end()  // the failed try would go on after the test
    }

    @Test("spec:messaging/unavailable-new-keys-are-tried-again")
    func keysUnavailable_isAFailedTry() async throws {
        let chat = try KeyChangeQueue()
        try chat.bobReinstalls()
        chat.server.isUnavailable = true
        let id = try chat.test.add("m1")
        await chat.server.fetches.wait(for: 1)
        await chat.test.waitUntilAsleep()
        #expect(try chat.test.tries(id) == 1)
        #expect(chat.test.queue.state(of: id) == .sending)

        chat.server.isUnavailable = false
        chat.test.clock.advance(by: .seconds(10))
        await chat.test.wait(for: "m1 sent")

        #expect(try chat.server.openStored() == ["m1"])
    }

    @Test("spec:messaging/forged-new-keys-are-not-trusted", arguments: ForgedSignature.allCases)
    func forgedKeys_changeNothingStored(forgery: ForgedSignature) async throws {
        let chat = try KeyChangeQueue()
        try chat.bobReinstalls()
        chat.server.forgery = forgery
        chat.server.holdsFetches = true
        let id = try chat.test.add("m1")
        await chat.server.fetches.wait(for: 1)
        let before = try chat.alice.trustState(of: "bob")

        chat.server.releaseFetch()
        await chat.test.waitUntilAsleep()

        #expect(chat.sessions.replacements.count == 1)
        #expect(try chat.test.tries(id) == 1)
        #expect(chat.test.link.writes.count == 1)
        #expect(chat.test.keysReplaced.isEmpty)
        #expect(try chat.alice.trustState(of: "bob") == before)
    }

    /// The session may have been replaced since, by the try over the new connection.
    @Test func keysFetchedForAnEarlierConnection_areNotUsed() async throws {
        let chat = try KeyChangeQueue()
        try chat.bobReinstalls()
        chat.server.holdsFetches = true
        let id = try chat.test.add("m1")
        await chat.server.fetches.wait(for: 1)
        let earlier = chat.test.queue.currentTry(to: "bob")
        let before = try chat.alice.trustState(of: "bob")

        chat.test.queue.connectionLost(.lost)
        chat.server.releaseFetch()
        await earlier?.value

        #expect(chat.sessions.replacements.isEmpty)
        #expect(try chat.alice.trustState(of: "bob") == before)
        #expect(try chat.test.tries(id) == 0)
        chat.server.holdsFetches = false
        chat.test.queue.connectionOpened()
        await chat.test.wait(for: "m1 sent")
        #expect(try chat.server.openStored() == ["m1"])
    }

    /// The first write ends only after the message was refused and sent again: that says nothing about the second.
    @Test(arguments: [true, false])
    func refusedBeforeTheWriteReturns_onlyTheSecondWriteCounts(firstFails: Bool) async throws {
        let chat = try KeyChangeQueue()
        try chat.bobReinstalls()
        chat.test.link.holds = true
        chat.test.link.answer = { _ in nil }
        let id = try chat.test.add("m1")
        await chat.test.link.writes.wait(for: 1)
        let first = chat.test.queue.currentTry(to: "bob")
        chat.test.link.holds = false
        chat.test.queue.handle(MessageReceipt(messageId: id, outcome: .recipientKeysChanged))
        await chat.test.link.writes.wait(for: 2)
        // The 24 hours, and the second write's receipt.
        await chat.test.clock.sleeps.wait(for: 2)

        chat.test.link.failsSends = firstFails
        chat.test.link.release()
        await first?.value
        await settle()

        #expect(chat.test.clock.sleeps.count == 2)
        #expect(chat.test.link.checks.isEmpty)
        chat.test.queue.handle(MessageReceipt(messageId: id, outcome: .accepted))
        #expect(chat.test.status(id) == .sent)
    }

    // MARK: - Other ways the keys change

    @Test func secondKeyChangeLater_isHandledToo() async throws {
        let chat = try KeyChangeQueue()
        for text in ["m1", "m2"] {
            try chat.bobReinstalls()
            try chat.test.add(text)
            await chat.test.wait(for: "\(text) sent")
        }

        #expect(chat.test.link.writes.count == 4)
        #expect(chat.server.fetches.count == 2)
        #expect(try chat.server.openStored() == ["m1", "m2"])
    }

    /// The contact's own message brought the new key, and a session to answer with.
    @Test func refusedAfterTheContactWroteFirst_isSentAgainWithoutAFetch() async throws {
        let chat = try KeyChangeQueue()
        let bob = try chat.bobReinstalls()
        _ = try await chat.addWithoutReceipt("m1")
        try bob.establisher.establishOutbound(with: chat.alice.bundle(oneTimePreKey: 1), recipientSub: "alice")
        #expect(try chat.alice.decrypt(try bob.encrypt("new phone", to: "alice"), from: "bob") == "new phone")

        chat.giveReceipts()
        await chat.test.wait(for: "m1 sent")

        #expect(chat.server.fetches.isEmpty)
        #expect(try chat.server.openStored() == ["m1"])
    }

    /// The key they wrote with was swapped on the way: the second try cannot be encrypted, so the new keys are fetched.
    @Test func swappedKeyWhileWaitingForTheRefusal_isRecovered() async throws {
        let chat = try KeyChangeQueue()
        try chat.bobReinstalls()
        _ = try await chat.addWithoutReceipt("m1")
        try chat.alice.storeStrayKey(for: "bob")

        chat.giveReceipts()
        await chat.test.wait(for: "m1 sent")

        #expect(chat.server.fetches.count == 1)
        #expect(chat.test.link.writes.count == 2)
        #expect(try chat.server.openStored() == ["m1"])
    }

    enum Finder: CaseIterable { case encrypting, firstSetUp }

    @Test("spec:messaging/stored-key-differs-from-the-session", arguments: Finder.allCases)
    func storedKeyDiffers_fetchesOnce_andSends(finder: Finder) async throws {
        let chat = try KeyChangeQueue()
        try chat.alice.storeStrayKey(for: "bob")
        if finder == .firstSetUp { try chat.alice.forgetSessions() }

        try chat.test.add("m1")
        try chat.test.add("m2")
        await chat.test.wait(for: "m2 sent")

        #expect(chat.server.fetches.count == 1)
        #expect(chat.test.link.writes.count == 2)
        #expect(try chat.server.openStored() == ["m1", "m2"])
    }

    /// The fetch that recovery on this phone used is the message's only one.
    @Test(arguments: Finder.allCases)
    func recoveredHere_thenRefused_isNotSent(finder: Finder) async throws {
        let chat = try KeyChangeQueue()
        try chat.alice.storeStrayKey(for: "bob")
        if finder == .firstSetUp { try chat.alice.forgetSessions() }
        chat.server.refusesEverything = true

        try chat.test.add("m1")
        await chat.test.wait(for: "m1 failed")

        #expect(chat.server.fetches.count == 1)
        #expect(chat.test.link.writes.count == 1)
    }

    /// The first session with a contact is not a recovery, so a change right after it is still recovered from.
    @Test func refusedAfterAnOrdinaryFirstSetUp_isSentAgain() async throws {
        let chat = try KeyChangeQueue()
        try chat.alice.forgetSessions()
        let id = try await chat.addWithoutReceipt("m1")
        #expect(chat.server.fetches.count == 1)

        chat.server.withheld = []
        try chat.bobReinstalls()
        chat.test.queue.handle(MessageReceipt(messageId: id, outcome: .recipientKeysChanged))
        await chat.test.wait(for: "m1 sent")

        #expect(chat.server.fetches.count == 2)
    }

    // MARK: - Logging

    /// Changed keys are expected and recovered from. A message that stays refused is an error.
    @Test(arguments: [false, true])
    func refusal_isLoggedAsAnError_unlessItIsRecoveredFrom(isRefusedAgain: Bool) async throws {
        let chat = try KeyChangeQueue()
        try chat.bobReinstalls()
        chat.server.refusesEverything = isRefusedAgain
        let start = Date()

        let id = try chat.test.add("secret words")
        await chat.test.wait(for: isRefusedAgain ? "secret words failed" : "secret words sent")

        func lines(_ level: OSLogEntryLog.Level) throws -> [String] {
            try logged(category: "conversation", level: level, since: start)
                .filter { $0.contains(id) && $0.contains("efused") }
        }
        let refused = "Message refused messageId=\(id) outcome=recipientKeysChanged"
        #expect(try lines(.notice) == (isRefusedAgain ? [refused, refused] : [refused]))
        #expect(try lines(.error) == (isRefusedAgain ? ["Refused again messageId=\(id)"] : []))
        #expect(try !logged(since: start).contains { $0.contains("secret words") })
    }
}

// MARK: - Refused over more than one connection

extension KeyChangeResendTests {
    /// Bob changes his keys twice, the second time while Alice has no connection.
    @Test func keysChangeAgainBetweenConnections_areFetchedAgain() async throws {
        let chat = try KeyChangeQueue()
        try await sentAgainWithoutReceipt(chat)

        chat.test.queue.connectionLost(.lost)
        chat.server.withheld = []
        chat.server.withholdsReceipts = false
        try chat.bobReinstalls()
        chat.test.queue.connectionOpened()
        await chat.test.wait(for: "m1 sent")

        #expect(chat.server.fetches.count == 2)
        #expect(chat.test.link.writes.count == 4)
        #expect(try chat.server.openStored().last == "m1")
    }

    /// Each connection allows one fetch, so a server that always refuses ends it on the first that lasts.
    @Test func refusedTwiceOnALaterConnection_isNotSent() async throws {
        let chat = try KeyChangeQueue()
        try await sentAgainWithoutReceipt(chat)

        chat.test.queue.connectionLost(.lost)
        chat.server.withheld = []
        chat.server.withholdsReceipts = false
        chat.server.refusesEverything = true
        chat.test.queue.connectionOpened()
        await chat.test.wait(for: "m1 failed")

        #expect(chat.server.fetches.count == 2)
        #expect(chat.test.link.writes.count == 4)
    }

    /// "m1" was refused and written again with the new keys, which was not answered yet.
    private func sentAgainWithoutReceipt(_ chat: KeyChangeQueue) async throws {
        try chat.bobReinstalls()
        _ = try await chat.addWithoutReceipt("m1")
        chat.server.withholdsReceipts = true
        chat.giveReceipts()
        await chat.test.link.writes.wait(for: 2)
    }
}
