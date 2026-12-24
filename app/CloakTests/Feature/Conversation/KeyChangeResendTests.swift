import Foundation
import Testing
@testable import Cloak

/// Messages the server refuses because Bob has new keys. Real libsignal stores for Alice and Bob; the server compares
/// keys as the real one does.
@Suite(.timeLimit(.minutes(1))) @MainActor struct KeyChangeResendTests {
    @Test("spec:messaging/refused-message-is-sent-again")
    func refusedMessage_isSentAgain_andTheContactOpensIt() async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        let bob = try chat.bobReinstalls()

        await (try chat.send("m1")).value

        #expect(chat.writtenIds == ["m1", "m1"])
        #expect(chat.transport.sent.last?.toIdentityKey == bob.identityKey.base64EncodedString())
        #expect(chat.reports == ["m1 sent"])
        #expect(try chat.storedStatuses() == [.sent])

        await (try chat.send("m2")).value
        #expect(try chat.server.openStored() == ["m1", "m2"])
        #expect(chat.server.fetches.count == 1)
        #expect(try chat.alice.store.changes(peerSub: "bob").count == 1)
        #expect(chat.clock.sleeping < 1)
    }

    enum Moment: CaseIterable { case beforeTheRefusal, duringTheFetch }

    @Test("spec:messaging/refused-after-leaving-the-chat", arguments: Moment.allCases)
    func refusedAfterLeaving_isStillSentAgain(moment: Moment) async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        chat.server.holdsFetches = true
        let sends = try await chat.sendWithoutReceipts("m1")

        if moment == .beforeTheRefusal { chat.connection.leave() }
        await chat.giveReceipts()
        await chat.server.fetches.wait(for: 1)
        if moment == .duringTheFetch { chat.connection.leave() }
        await settle()
        #expect(try chat.storedStatuses() == [.sending])
        #expect(chat.transport.disconnects.isEmpty)
        #expect(chat.background.ended.isEmpty)

        chat.server.releaseFetch()
        await sends[0].value

        #expect(try chat.server.openStored() == ["m1"])
        #expect(try chat.storedStatuses() == [.sent])
        await chat.background.ended.wait(for: 1)
        #expect(chat.transport.disconnects.count == 1)
    }

    // MARK: - Order

    @Test("spec:messaging/several-refused-messages-keep-their-order")
    func severalRefused_fetchOnce_andKeepTheirOrder() async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        let sends = try await chat.sendWithoutReceipts("m1", "m2", "m3")

        await chat.giveReceipts()
        for send in sends { await send.value }

        #expect(chat.writtenIds == ["m1", "m2", "m3", "m1", "m2", "m3"])
        #expect(chat.server.fetches.count == 1)
        #expect(try chat.server.openStored() == ["m1", "m2", "m3"])
        #expect(try chat.storedStatuses() == [.sent, .sent, .sent])
    }

    @Test func messageTypedDuringTheFetch_goesOutLast() async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        chat.server.holdsFetches = true
        var sends = [try chat.send("m1")]
        await chat.server.fetches.wait(for: 1)

        sends.append(try chat.send("m2"))
        sends.append(try chat.send("m3"))
        await settle()
        #expect(chat.writtenIds == ["m1"])
        #expect(try chat.storedStatuses() == [.sending, .sending, .sending])

        chat.server.releaseFetch()
        for send in sends { await send.value }

        #expect(chat.writtenIds == ["m1", "m1", "m2", "m3"])
        #expect(try chat.server.openStored() == ["m1", "m2", "m3"])
        #expect(chat.server.fetches.count == 1)
    }

    // MARK: - Limits

    @Test("spec:messaging/second-refusal-fails-the-message")
    func refusedTwice_fails_andIsNotSentAThirdTime() async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        chat.server.refusesEverything = true

        await (try chat.send("m1")).value
        await settle()

        #expect(chat.writtenIds == ["m1", "m1"])
        #expect(chat.server.fetches.count == 1)
        #expect(chat.reports == ["m1 failed"])
        #expect(try chat.storedStatuses() == [.failed])
    }

    @Test("spec:messaging/unavailable-new-keys-fail-the-message")
    func unavailableKeys_failTheMessage() async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        chat.server.holdsFetches = true
        chat.server.isUnavailable = true
        let refused = try await chat.sendWithoutReceipts("m1", "m2")
        await chat.giveReceipts()
        await chat.server.fetches.wait(for: 1)
        let held = try chat.send("m3")
        await settle()

        chat.server.releaseFetch()
        for send in refused { await send.value }
        #expect(chat.reports == ["m1 failed", "m2 failed"])

        // The one held back goes on, is refused itself, and finds the keys.
        await chat.server.fetches.wait(for: 2)
        chat.server.isUnavailable = false
        chat.server.releaseFetch()
        await held.value

        #expect(try chat.storedStatuses() == [.failed, .failed, .sent])
        #expect(chat.writtenIds == ["m1", "m2", "m3", "m3"])
        #expect(try chat.server.openStored() == ["m3"])
    }

    @Test("spec:messaging/forged-new-keys-are-not-trusted", arguments: ForgedSignature.allCases)
    func forgedNewKeys_failTheMessage_andKeepKeyAndSession(forgery: ForgedSignature) async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        chat.server.forgery = forgery
        chat.server.holdsFetches = true
        let send = try chat.send("m1")
        await chat.server.fetches.wait(for: 1)
        let before = try chat.alice.trustState(of: "bob")

        chat.server.releaseFetch()
        await send.value

        #expect(chat.sessions.replacements.count == 1)
        #expect(chat.reports == ["m1 failed"])
        #expect(chat.writtenIds == ["m1"])
        #expect(try chat.alice.trustState(of: "bob") == before)
    }

    @Test("spec:message-history/late-refusal-leaves-the-message-failed")
    func lateRefusal_staysFailed_andIsNotSentAgain() async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        let send = try await chat.sendWithoutReceipts("m1")[0]
        chat.clock.advance(by: .seconds(10))
        await send.value

        await chat.giveReceipts()
        await settle()

        #expect(chat.reports == ["m1 failed"])
        #expect(try chat.storedStatuses() == [.failed])
        #expect(chat.writtenIds == ["m1"])
        #expect(chat.server.fetches.isEmpty)
    }

    // MARK: - Other ways the keys change

    @Test func secondKeyChangeLater_isHandledToo() async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        for messageId in ["m1", "m2"] {
            try chat.bobReinstalls()
            await (try chat.send(messageId)).value
        }

        #expect(chat.writtenIds == ["m1", "m1", "m2", "m2"])
        #expect(chat.reports == ["m1 sent", "m2 sent"])
        #expect(chat.server.fetches.count == 2)
        #expect(try chat.server.openStored() == ["m1", "m2"])
    }

    /// The contact's own message brought the new key, and a session to answer with.
    @Test func refusedAfterTheContactWroteFirst_isSentAgainWithoutAFetch() async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        let bob = try chat.bobReinstalls()
        let send = try await chat.sendWithoutReceipts("m1")[0]
        try bob.establisher.establishOutbound(with: chat.alice.bundle(oneTimePreKey: 1), recipientSub: "alice")
        #expect(try chat.alice.decrypt(try bob.encrypt("new phone", to: "alice"), from: "bob") == "new phone")

        await chat.giveReceipts()
        await send.value

        #expect(chat.server.fetches.isEmpty)
        #expect(chat.reports == ["m1 sent"])
        #expect(try chat.server.openStored() == ["m1"])
    }

    /// The key they wrote with was swapped on the way: the second try cannot be encrypted, so the new keys are fetched.
    @Test func swappedKeyWhileWaitingForTheRefusal_isRecovered() async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.bobReinstalls()
        let send = try await chat.sendWithoutReceipts("m1")[0]
        try chat.alice.storeStrayKey(for: "bob")

        await chat.giveReceipts()
        await send.value

        #expect(chat.server.fetches.count == 1)
        #expect(chat.writtenIds == ["m1", "m1"])
        #expect(chat.reports == ["m1 sent"])
        #expect(try chat.server.openStored() == ["m1"])
    }

    enum Finder: CaseIterable { case encrypting, firstSetUp }

    @Test("spec:messaging/stored-key-differs-from-the-session", arguments: Finder.allCases)
    func storedKeyDiffersFromTheSession_isRecovered(finder: Finder) async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.alice.storeStrayKey(for: "bob")
        if finder == .firstSetUp { try chat.alice.forgetSessions() }

        await (try chat.send("m1")).value
        await (try chat.send("m2")).value

        #expect(chat.server.fetches.count == 1)
        #expect(chat.reports == ["m1 sent", "m2 sent"])
        #expect(chat.writtenIds == ["m1", "m2"])
        #expect(try chat.server.openStored() == ["m1", "m2"])
    }

    /// The fetch and the try that recovery on this phone used are the message's only ones.
    @Test(arguments: Finder.allCases)
    func recoveredHere_thenRefused_fails(finder: Finder) async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.alice.storeStrayKey(for: "bob")
        if finder == .firstSetUp { try chat.alice.forgetSessions() }
        chat.server.refusesEverything = true

        await (try chat.send("m1")).value
        await settle()

        #expect(chat.server.fetches.count == 1)
        #expect(chat.writtenIds == ["m1"])
        #expect(chat.reports == ["m1 failed"])
    }

    /// The first session with a contact is not a recovery, so a change right after it is still recovered from.
    @Test func refusedAfterAnOrdinaryFirstSetUp_isSentAgain() async throws {
        let chat = try KeyChangeScenario()
        await chat.open()
        try chat.alice.forgetSessions()
        let send = try await chat.sendWithoutReceipts("m1")[0]
        #expect(chat.server.fetches.count == 1)

        chat.server.withheld = []
        chat.transport.answer("m1", .recipientKeysChanged)
        try chat.bobReinstalls()
        chat.server.withholdsReceipts = false
        await send.value

        #expect(chat.server.fetches.count == 2)
        #expect(chat.reports == ["m1 sent"])
    }
}
