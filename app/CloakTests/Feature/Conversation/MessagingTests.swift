import Foundation
import Testing
@testable import Cloak

private typealias Scenario = MessagingScenario

/// The app's one connection, its queue and its receiver working together under the screens.
@Suite(.timeLimit(.minutes(1))) @MainActor struct MessagingTests {
    // MARK: - One connection

    @Test("spec:messaging/one-connection-serves-every-chat")
    func movingBetweenChats_usesOneConnection() async throws {
        let test = try Scenario()
        await test.open()
        let list = test.makeList()
        list.open()

        for contact in ["bob", "carol", "bob"] {
            let chat = test.openChat(with: contact)
            #expect(chat.send("to \(contact)"))
            await test.wait { chat.bubbles.last?.state == .sent }
            try await test.deliver("from \(contact)", id: UUID().uuidString, from: contact)
            #expect(chat.bubbles.contains { $0.text == "from \(contact)" })
            list.load()
        }

        #expect(test.made.count == 1)
        #expect(test.transport(0).attempts.count == 1)
        #expect(test.transport(0).sent.map(\.toSub) == ["bob", "carol", "bob"])
    }

    @Test("spec:message-history/message-for-another-chat-is-saved")
    func messageForAnotherChat_isSaved() async throws {
        let test = try Scenario()
        await test.open()
        let bobs = test.openChat(with: "bob")

        try await test.deliver("hello from carol", from: "carol")

        #expect(bobs.bubbles.isEmpty)
        #expect(bobs.error == nil)
        #expect(test.openChat(with: "carol").bubbles.map(\.text) == ["hello from carol"])
    }

    // MARK: - Leaving a chat

    @Test("spec:message-history/leaving-the-chat-does-not-stop-a-message")
    func leavingTheChat_goesOnSending() async throws {
        let test = try Scenario([ScriptedTransport(receipt: nil)])
        await test.open()
        var chat: ChatThreadViewModel? = test.openChat()
        chat?.send("m1")
        chat?.send("m2")
        await test.transport(0).writes.wait(for: 1)
        weak let left = chat
        chat = nil
        #expect(left == nil)

        let again = test.openChat()
        #expect(Dictionary(uniqueKeysWithValues: again.bubbles.map { ($0.text, $0.state) })
            == ["m1": .sending, "m2": .waiting])
        test.transport(0).answerTo = { _ in .accepted }
        test.transport(0).answer(try #require(again.bubbles.first { $0.text == "m1" }).id, .accepted)
        await test.wait { again.bubbles.allSatisfy { $0.state == .sent } }

        #expect(again.bubbles.map(\.state) == [.sent, .sent])
        #expect(try test.stored().map(\.status) == [.sent, .sent])
        #expect(test.transport(0).sent.count == 2)
    }

    @Test("spec:messaging/refused-after-leaving-the-chat")
    func refusedAfterLeavingTheChat_isSentAgain() async throws {
        let (alice, oldBob) = try Install.chattingPair()
        let server = ContactServer(contact: oldBob)
        server.contact = try Install("bob")
        let transport = ScriptedTransport(receipt: nil)
        let test = try Scenario([transport], database: alice.database, keys: .init(
            crypto: alice.crypto, bundles: server, sessions: alice.establisher))
        await test.open()
        server.withholdsReceipts = true
        transport.answerTo = { server.receive($0) }
        var chat: ChatThreadViewModel? = test.openChat()
        chat?.send("m1")
        await transport.writes.wait(for: 1)
        chat = nil

        server.withholdsReceipts = false
        for receipt in server.withheld { transport.answer(receipt.messageId, receipt.outcome) }
        await test.wait { (try? test.stored().first?.status) == .sent }

        #expect(Set(transport.sent.map(\.messageId)).count == 1)
        #expect(transport.sent.count == 2)
        #expect(server.fetches.count == 1)
        #expect(try server.openStored() == ["m1"])
        #expect(test.events.contains(.keysChanged(peerSub: "bob")))
    }

    // MARK: - Opening a chat

    /// Saved and told of between the moment the chat begins to open and the moment it has read its history.
    @Test func messageDuringOpening_showsOnce() async throws {
        let test = try Scenario()
        await test.open()
        try await test.deliver("before", at: 10)
        let during = StoredMessage(
            messageId: "during", conversationId: ConversationKey.of(["alice", "bob"]), peerSub: "bob", isMine: false,
            sentAt: Date(timeIntervalSince1970: 20), body: "during", status: .sent)
        // Each time the history is read, so also when the fetch below ends.
        let chat = test.makeChat(repository: InterruptedRepository(test.repository) {
            try test.repository.save(during)
            test.messaging.events.post(.received(during))
        })

        chat.open()
        #expect(chat.bubbles.map(\.text) == ["before", "during"])
        try await test.deliver("after", at: 30)
        await test.messaging.refresh()

        #expect(chat.bubbles.map(\.text) == ["before", "during", "after"])
    }

    /// The other half: it came after the history was read.
    @Test func messageDuringOpening_notInTheHistoryYet_showsOnce() async throws {
        let test = try Scenario()
        await test.open()
        let chat = test.makeChat(repository: InterruptedRepository(test.repository) {
            test.messaging.events.post(.received(StoredMessage(
                messageId: "during", conversationId: "c", peerSub: "bob", isMine: false,
                sentAt: Date(timeIntervalSince1970: 20), body: "during", status: .sent)))
        })
        try await test.deliver("before", at: 10)

        chat.open()

        #expect(chat.bubbles.map(\.text) == ["before", "during"])
    }

    @Test func messagesWaitingWhenAChatOpens_areNotShownAsSent() throws {
        let test = try Scenario()
        try test.add("m1")

        let chat = test.openChat()

        #expect(chat.bubbles.map(\.state) == [.waiting])
    }

    /// The store still has it as being sent.
    @Test func resultNotSavedYet_isShownWhenAChatOpens() async throws {
        let test = try Scenario()
        await test.open()
        test.store.failing = [.finish]
        try test.add("m1")
        await test.wait { test.events.contains { if case .outgoing(_, _, .sent) = $0 { true } else { false } } }
        #expect(try test.stored().map(\.status) == [.sending])

        #expect(test.openChat().bubbles.map(\.state) == [.sent])
    }

    // MARK: - Receiving

    @Test func savedMessage_isConfirmed_andSoIsASecondCopy() async throws {
        let phone = try ReceivingPhone()
        let test = try Scenario(database: phone.alice.database, receiver: phone.receiver)
        await test.open()
        let message = MessageEnvelope(try phone.bobWrites("hello"))

        await test.deliver(message)
        await test.pass { test.saved.calls.count == 1 }
        await test.deliver(message)
        await test.pass { test.saved.calls.count == 2 }

        #expect(test.saved.requests == [["m1"], ["m1"]])
        #expect(try test.stored().map(\.body) == ["hello"])
        #expect(test.events.filter { if case .received = $0 { true } else { false } }.count == 1)
    }

    @Test func fetchedMessage_isConfirmed() async throws {
        let phone = try ReceivingPhone()
        let backlog = ServedBacklog()
        backlog.messages = [BacklogMessage(try phone.bobWrites("missed"))]
        let test = try Scenario(database: phone.alice.database, receiver: phone.receiver,
                                backlog: backlog.sync(to: phone.receiver, in: phone.alice.database))

        await test.open()
        await test.pass { test.saved.calls.count == 1 }

        #expect(test.saved.requests == [["m1"]])
    }

    @Test func liveSaveFails_isFetchedAgain() async throws {
        let phone = try ReceivingPhone()
        let backlog = ServedBacklog()
        let test = try Scenario(database: phone.alice.database, receiver: phone.receiver,
                                backlog: backlog.sync(to: phone.receiver, in: phone.alice.database))
        await test.open()
        await backlog.fetches.wait(for: 1)
        let chat = test.openChat()
        let message = try phone.bobWrites("hello")
        try phone.refuse("INSERT ON message")

        await test.deliver(MessageEnvelope(message))

        #expect(try phone.stored().isEmpty)
        #expect(chat.bubbles.isEmpty)
        #expect(chat.error == nil)
        #expect(test.sync.isBlocked)
        try phone.stopRefusing()
        backlog.messages = [BacklogMessage(message)]
        await test.pass { !chat.bubbles.isEmpty }

        #expect(chat.bubbles.map(\.text) == ["hello"])
        #expect(!test.sync.isBlocked)
        await test.pass { test.saved.calls.count == 1 }
        #expect(test.saved.requests == [["m1"]])
    }

    @Test func unopenableMessage_isToldOf_andNotConfirmed() async throws {
        let phone = try ReceivingPhone()
        let test = try Scenario(database: phone.alice.database, receiver: phone.receiver)
        await test.open()
        let (bobs, carols) = (test.openChat(with: "bob"), test.openChat(with: "carol"))

        await test.deliver(MessageEnvelope(try phone.tampered(id: "bad")))

        #expect(test.events.contains(.unopened(peerSub: "bob")))
        #expect(bobs.error == "A message couldn't be opened on this device and was skipped.")
        #expect(carols.error == nil)
        #expect(try phone.confirmations.pendingIds().isEmpty)

        try phone.unopened.markTold(["bad"])
        test.messaging.confirmationsAdded()
        await test.pass { test.saved.calls.count == 1 }
        #expect(test.saved.requests == [["bad"]])
    }

    /// The server sends it again when it did not get the confirmation. Nothing else is due that would send another.
    @Test func secondCopyOfAMessageAlreadyToldOf_isConfirmedAgain() async throws {
        let phone = try ReceivingPhone()
        let test = try Scenario(database: phone.alice.database, receiver: phone.receiver)
        await test.open()
        let bad = MessageEnvelope(try phone.tampered(id: "bad"))
        await test.deliver(bad)
        try phone.unopened.markTold(["bad"])
        test.messaging.confirmationsAdded()
        await test.passAMinute()
        #expect(test.saved.requests == [["bad"]])

        await test.deliver(bad)
        await test.passAMinute()

        #expect(test.saved.requests == [["bad"], ["bad"]])
    }

    /// The server always names the sender. Without that nobody can say whose session the message is for.
    @Test func messageWithoutASender_isLeftToTheServer() async throws {
        let phone = try ReceivingPhone()
        let test = try Scenario(database: phone.alice.database, receiver: phone.receiver)
        await test.open()

        await test.deliver(try .readable("hello", id: "m1", from: nil))

        #expect(try phone.unopened.untold(from: nil).isEmpty)
        #expect(try phone.confirmations.pendingIds().isEmpty)
        #expect(!test.sync.isBlocked)
    }

    @Test func receiptForAnUnknownMessage_changesNothing() async throws {
        let test = try Scenario()
        await test.open()
        try test.save("not sent", at: 10, isMine: true, status: .failed)
        let chat = test.openChat()
        let reads = test.transport(0).reads.count

        test.transport(0).answer("somebody else's", .accepted)
        await test.transport(0).reads.wait(for: reads + 1)

        #expect(chat.bubbles.map(\.state) == [.notSent(canTryAgain: true)])
    }

    // MARK: - Connecting

    @Test func awayFor3Seconds_showsConnecting() async throws {
        let test = try Scenario([ScriptedTransport(holdsFirst: true)])
        test.messaging.enterForeground()
        #expect(!test.messaging.showsConnecting)
        await test.clock.sleeps.wait(for: 1)

        test.clock.advance(by: .seconds(3))
        await test.wait { test.messaging.showsConnecting }
        test.transport(0).release()
        await test.waitUntilOpen()

        #expect(!test.messaging.showsConnecting)
    }

    @Test func fetchingFailsFor3Seconds_showsConnecting() async throws {
        let test = try Scenario(backlog: GatedSync(Array(repeating: .unreachable, count: 3)))
        await test.open()

        await test.pass { test.messaging.showsConnecting }
        #expect(test.connection.state == .open)
        await test.pass { !test.messaging.showsConnecting }
    }
}

/// Real storage that something happens to while a chat's history is being read.
private final class InterruptedRepository: MessageRepository {
    private let stored: any MessageRepository
    private let interruption: @MainActor () throws -> Void

    init(_ stored: any MessageRepository, interruption: @escaping @MainActor () throws -> Void) {
        self.stored = stored
        self.interruption = interruption
    }

    func save(_ message: StoredMessage) throws { try stored.save(message) }
    func contains(messageId: String) throws -> Bool { try stored.contains(messageId: messageId) }
    func latestPerConversation() throws -> [StoredMessage] { try stored.latestPerConversation() }

    func loadThread(conversationId: String) throws -> [StoredMessage] {
        // Only a chat's view model reads threads, on the main actor.
        try MainActor.assumeIsolated { try interruption() }
        return try stored.loadThread(conversationId: conversationId)
    }
}
