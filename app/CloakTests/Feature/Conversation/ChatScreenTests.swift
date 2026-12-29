import os
import SwiftUI
import Testing
import UIKit
@testable import Cloak

/// The states of the user's messages in the chat, and "Try again".
@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor struct ChatScreenTests {
    private let test: MessagingScenario

    init() throws { test = try MessagingScenario() }

    private func saveMine(_ text: String, at seconds: TimeInterval, as status: MessageStatus) throws {
        try test.save(text, at: seconds, isMine: true, status: status)
    }

    private func texts(_ chat: ChatThreadViewModel) -> [String] { chat.bubbles.map(\.text) }

    // MARK: - States

    /// Right after launch the queue knows nothing yet of a message that the store has as being sent.
    @Test func storedMessages_showTheirStates() throws {
        try saveMine("a", at: 1, as: .sent)
        try saveMine("b", at: 2, as: .failed)
        try saveMine("c", at: 3, as: .rejected)
        try saveMine("d", at: 4, as: .sending)
        try test.save("e", at: 5)

        #expect(test.openChat().bubbles.map(\.state) == [
            .sent, .notSent(canTryAgain: true), .notSent(canTryAgain: false), .waiting, nil
        ])
    }

    @Test func messageWrittenWithoutConnection_isWaiting_andItsLabelChangesOnceSent() async throws {
        let accessibility = try AccessibilitySwitch(turningOn: .automation)
        defer { accessibility.turnOff() }
        let chat = test.openChat()
        let window = try TestWindow(ChatThreadView(model: chat))
        defer { window.close() }
        chat.send("hello")
        _ = try await window.text(showing: "hello", "Waiting to send")

        await test.open()

        try await window.untilDrawn("the sent label") {
            window.accessibilityLabels().contains { $0.hasPrefix("hello, ") && $0.hasSuffix(", Sent") }
        }
        #expect(!window.accessibilityLabels().contains { $0.hasSuffix("Waiting to send") })
    }

    @Test func rejected_hasNoTryAgain() async throws {
        let accessibility = try AccessibilitySwitch(turningOn: .automation)
        defer { accessibility.turnOff() }
        try saveMine("refused", at: 1, as: .rejected)
        let window = try TestWindow(ChatThreadView(model: test.makeChat()))
        defer { window.close() }

        _ = try await window.text(showing: "refused", "Not sent")

        #expect(window.accessibilityLabels().contains { $0.hasSuffix(", Not sent") })
        #expect(!window.accessibilityLabels().contains { $0.hasPrefix("Try again") })
    }

    @Test func tryAgain_isAButtonOf44Points() async throws {
        let accessibility = try AccessibilitySwitch(turningOn: .automation)
        defer { accessibility.turnOff() }
        try saveMine("lost", at: 1, as: .failed)
        let chat = test.makeChat()
        let window = try TestWindow(ChatThreadView(model: chat))
        defer { window.close() }
        _ = try await window.text(showing: "Not sent", "Try again")

        let button = try #require(window.accessibilityElement(labelled: "Try again, lost"))

        #expect(button.accessibilityTraits.contains(.button))
        #expect(button.accessibilityFrame.height >= 44)
        #expect(button.accessibilityFrame.width >= 44)
        #expect(button.accessibilityActivate())
        #expect(chat.bubbles.map(\.state) == [.waiting])
        try await window.untilDrawn("the chat without the button") {
            window.accessibilityElement(labelled: "Try again, lost") == nil
        }
    }

    /// The asterisks are the user's, not formatting.
    @Test func tryAgain_namesTheMessageAsWritten() async throws {
        let accessibility = try AccessibilitySwitch(turningOn: .automation)
        defer { accessibility.turnOff() }
        try saveMine("a **lost** one", at: 1, as: .failed)
        let window = try TestWindow(ChatThreadView(model: test.makeChat()))
        defer { window.close() }
        _ = try await window.text(showing: "Not sent", "Try again")

        let labels = window.accessibilityLabels().filter { $0.hasPrefix("Try again") }

        #expect(labels.contains("Try again, a **lost** one"), "\(labels)")
    }

    // MARK: - Trying again

    @Test func tryAgain_movesTheMessageToTheEnd_asOnOpeningAgain_andSendsItWithTheSameId() async throws {
        try saveMine("first", at: 1, as: .failed)
        try test.save("reply", at: 2)
        try saveMine("last", at: 3, as: .sent)
        let chat = test.openChat()
        await test.open()

        chat.tryAgain("first")

        #expect(texts(chat) == ["reply", "last", "first"])
        #expect(chat.bubbles.last?.sentAt == OutgoingScenario.start)
        #expect(texts(test.openChat()) == texts(chat))
        await test.wait { chat.bubbles.last?.state == .sent }
        #expect(test.transport(0).sent.map(\.messageId) == ["first"])
        #expect(chat.error == nil)
    }

    @Test func tryAgainTwice_sendsOnce() async throws {
        try saveMine("lost", at: 1, as: .failed)
        let chat = test.openChat()
        await test.open()

        chat.tryAgain("lost")
        chat.tryAgain("lost")
        await test.wait { chat.bubbles.last?.state == .sent }
        await test.passAMinute()

        #expect(test.transport(0).sent.count == 1)
        #expect(texts(chat) == ["lost"])
        #expect(chat.error == nil)
    }

    @Test func tryAgainThatCannotBeSaved_leavesTheMessageInPlace_andShowsTheError() throws {
        try saveMine("lost", at: 1, as: .failed)
        try test.save("reply", at: 2)
        let chat = test.openChat()
        test.store.failing = [.requeue]

        chat.tryAgain("lost")

        #expect(chat.error == "Your message couldn't be sent.")
        #expect(texts(chat) == ["lost", "reply"])
        #expect(chat.bubbles.first?.state == .notSent(canTryAgain: true))
        test.store.failing = []
        chat.tryAgain("lost")
        #expect(chat.error == nil)
        #expect(texts(chat) == ["reply", "lost"])
    }

    /// It takes its place when the chat is opened again.
    @Test func tryAgain_withAnUnreadableHistory_stillSendsTheMessage() async throws {
        try saveMine("lost", at: 1, as: .failed)
        try test.save("reply", at: 2)
        let repository = BreakableThreads(test.repository)
        let chat = test.makeChat(repository: repository)
        chat.open()
        await test.fetch()
        repository.isBroken = true

        chat.tryAgain("lost")

        await test.wait { chat.bubbles.first?.state == .sent }
        #expect(texts(chat) == ["lost", "reply"])
        #expect(chat.error == nil)
        #expect(texts(test.openChat()) == ["reply", "lost"])
    }

    /// The row that moved is not a new one, so the number of rows stays.
    @Test func tryAgain_scrollsToTheMovedMessage() async throws {
        try saveMine("lost", at: 0, as: .failed)
        for second in 1...40 { try test.save("message \(second)", at: TimeInterval(second)) }
        let chat = test.makeChat()
        let window = try TestWindow(ChatThreadView(model: chat))
        defer { window.close() }
        let list = try await window.shown(UIScrollView.self)
        try await window.untilDrawn("the opened chat at its end") { list.isLong && list.isAtEnd }
        list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)

        chat.tryAgain("lost")

        try await window.untilDrawn("the end of the chat") { list.isAtEnd }
    }

    /// The button makes the last row taller, below what the user sees.
    @Test func lastMessageFails_theButtonComesIntoView() async throws {
        let test = try MessagingScenario([ScriptedTransport(receipt: .rejected)])
        for second in 1...40 { try test.save("message \(second)", at: TimeInterval(second)) }
        try test.save("lost", at: 41, isMine: true, status: .sending)
        let chat = test.makeChat()
        let window = try TestWindow(ChatThreadView(model: chat))
        defer { window.close() }
        let list = try await window.shown(UIScrollView.self)
        try await window.untilDrawn("the opened chat at its end") { list.isLong && list.isAtEnd }
        let height = list.contentSize.height

        test.messaging.events.post(.outgoing(messageId: "lost", peerSub: "bob", .notSent(canTryAgain: true)))

        try await window.untilDrawn("the button") { list.contentSize.height > height + 40 && list.isAtEnd }
    }
}

// MARK: - Too long to try again

extension ChatScreenTests {
    private var tooLong: String { String(repeating: "a", count: MessageContent.maximumSize) }

    /// An earlier build can have left one: it would only be refused again.
    @Test func storedUnsentMessageThatIsTooLong_hasNoTryAgain() throws {
        try saveMine(tooLong, at: 1, as: .failed)
        try saveMine("short", at: 2, as: .failed)

        let chat = test.openChat()
        chat.tryAgain(tooLong)

        #expect(chat.bubbles.map(\.state) == [.notSent(canTryAgain: false), .notSent(canTryAgain: true)])
        #expect(try test.statuses()[tooLong] == .failed)
    }

    /// The queue gives up on one that is 24 hours old before it looks at its length.
    @Test func oldMessageThatIsTooLong_failsInTheOpenChat_withoutTryAgain() async throws {
        let written = OutgoingScenario.start.addingTimeInterval(-25 * 60 * 60)
        for (id, body) in [("long", tooLong), ("short", "short")] {
            try test.store.stored.enqueue(StoredMessage(
                messageId: id, conversationId: ConversationKey.of(["alice", "bob"]), peerSub: "bob", isMine: true,
                sentAt: written, body: body, status: .sending))
        }
        let chat = test.openChat()
        #expect(chat.bubbles.map(\.state) == [.waiting, .waiting])

        await test.open()

        #expect(chat.bubbles.first { $0.id == "long" }?.state == .notSent(canTryAgain: false))
        #expect(chat.bubbles.first { $0.id == "short" }?.state == .notSent(canTryAgain: true))
    }
}

// MARK: - An unreadable history while offline

extension ChatScreenTests {
    /// The second time the queue cannot read the store either, so it knows nothing of the message.
    @Test(arguments: [false, true])
    func tryAgainOffline_withAnUnreadableHistory_showsTheMessageWaiting(queueFailsToo: Bool) throws {
        try saveMine("lost", at: 1, as: .failed)
        let repository = BreakableThreads(test.repository)
        let chat = test.makeChat(repository: repository)
        chat.open()
        // The queue reads the store once before it takes anything.
        try test.queue.resume()
        repository.isBroken = true
        if queueFailsToo { test.store.failing = [.queued] }

        chat.tryAgain("lost")

        #expect(chat.bubbles.map(\.state) == [.waiting])
    }
}

// MARK: - An unreadable history that can be read again

extension ChatScreenTests {
    private static let unreadable = "Couldn't load this conversation from this device. Reopen it to retry."

    /// Every sync reads the history again.
    @Test func historyReadAgain_takesTheErrorAway() async throws {
        try test.save("hello", at: 1)
        let repository = BreakableThreads(test.repository)
        repository.isBroken = true
        let chat = test.makeChat(repository: repository)
        chat.open()
        await test.fetch()
        #expect(chat.error == Self.unreadable)

        repository.isBroken = false
        await test.fetch()

        #expect(chat.error == nil)
        #expect(texts(chat) == ["hello"])
    }

    @Test func historyReadAgain_keepsAnotherError() async throws {
        let chat = test.openChat()
        await test.fetch()
        test.store.failing = [.enqueue]
        chat.send("hello")

        await test.fetch()

        #expect(chat.error == "Your message couldn't be sent.")
    }
}

// MARK: - Reading older messages

extension ChatScreenTests {
    /// A long chat whose last message is the user's, read from its top.
    private func openAtTheTop(lastMessage status: MessageStatus) async throws -> (TestWindow, UIScrollView) {
        for second in 1...40 { try test.save("message \(second)", at: TimeInterval(second)) }
        try saveMine("lost", at: 41, as: status)
        let window = try TestWindow(ChatThreadView(model: test.makeChat()))
        let list = try await window.shown(UIScrollView.self)
        try await window.untilDrawn("the opened chat at its end") { list.isLong && list.isAtEnd }
        list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
        try await window.untilDrawn("the top of the chat") { !list.isAtEnd }
        return (window, list)
    }

    /// Longer than a scroll takes.
    private func letAScrollHappen(in window: TestWindow) async throws {
        var frames = 0
        try await window.untilDrawn("a second more") {
            frames += 1
            return frames > 60
        }
    }

    @Test func lastMessageFails_whileReadingOlderOnes_theListStays() async throws {
        let (window, list) = try await openAtTheTop(lastMessage: .sending)
        defer { window.close() }
        let (height, offset) = (list.contentSize.height, list.contentOffset.y)

        test.messaging.events.post(.outgoing(messageId: "lost", peerSub: "bob", .notSent(canTryAgain: true)))
        try await window.untilDrawn("the button") { list.contentSize.height > height + 40 }
        try await letAScrollHappen(in: window)

        #expect(list.contentOffset.y == offset)
    }

    /// A late "accepted" takes the button away, which shows nothing new.
    @Test func buttonGoes_whileReadingOlderMessages_theListStays() async throws {
        let (window, list) = try await openAtTheTop(lastMessage: .failed)
        defer { window.close() }
        let (height, offset) = (list.contentSize.height, list.contentOffset.y)

        test.messaging.events.post(.outgoing(messageId: "lost", peerSub: "bob", .sent))
        try await window.untilDrawn("no button") { list.contentSize.height < height - 40 }
        try await letAScrollHappen(in: window)

        #expect(list.contentOffset.y == offset)
    }
}

/// A repository whose threads can be read until the test says otherwise.
private final class BreakableThreads: MessageRepository {
    struct Failure: Error {}

    private let base: any MessageRepository
    private let broken = OSAllocatedUnfairLock(initialState: false)

    init(_ base: any MessageRepository) { self.base = base }

    var isBroken: Bool {
        get { broken.withLock { $0 } }
        set { broken.withLock { $0 = newValue } }
    }

    func save(_ message: StoredMessage) throws { try base.save(message) }
    func contains(messageId: String) throws -> Bool { try base.contains(messageId: messageId) }
    func latestPerConversation() throws -> [StoredMessage] { try base.latestPerConversation() }

    func loadThread(conversationId: String) throws -> [StoredMessage] {
        guard !isBroken else { throw Failure() }
        return try base.loadThread(conversationId: conversationId)
    }
}
