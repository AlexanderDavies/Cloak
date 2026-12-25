import Foundation
import Testing
@testable import Cloak

/// A message counts as sent once the server's receipt says that it was accepted. What the chat's screen makes of a
/// receipt that comes late is in `LateReceiptTests.swift`.
@Suite(.timeLimit(.minutes(1))) @MainActor struct MessageReceiptTests {
    private static let sendError = "Your message couldn't be sent."
    private static let connectError = "Couldn't connect for new messages. Reopen the conversation to retry."

    @Test("spec:message-history/accepted-message-is-marked-sent")
    func accepted_marksSent_onScreenAndInTheStore() async throws {
        let transport = ScriptedTransport(receipt: nil)
        let chat = try ConnectionScenario([transport])
        let model = chat.makeModel()
        let visit = await model.open(over: transport)
        let send = Task { await model.send("hi") }
        await chat.clock.sleeps.wait(for: 1)
        #expect(model.bubbles.map(\.status) == [.sending])
        #expect(try chat.storedStatuses() == [.sending])

        transport.answer(try #require(transport.sent.first?.messageId), .accepted)
        await send.value

        #expect(model.bubbles.map(\.status) == [.sent])
        #expect(try chat.storedStatuses() == [.sent])
        #expect(model.error == nil)
        #expect(chat.clock.sleeping < 1)
        visit.cancel()
    }

    @Test("spec:message-history/rejected-message-is-marked-failed")
    func rejected_marksFailed() async throws {
        let transport = ScriptedTransport(receipt: .rejected)
        let chat = try ConnectionScenario([transport])
        let model = chat.makeModel()
        let visit = await model.open(over: transport)

        await model.send("hi")

        #expect(model.bubbles.map(\.status) == [.failed])
        #expect(try chat.storedStatuses() == [.failed])
        #expect(model.error == Self.sendError)
        visit.cancel()
    }

    enum Silence: CaseIterable { case noReceipt, lostConnection }

    @Test("spec:message-history/missing-receipt-fails-the-message", arguments: Silence.allCases)
    func noReceiptIn10Seconds_orLostConnection_marksFailed(silence: Silence) async throws {
        let transport = ScriptedTransport(receipt: nil)
        let chat = try ConnectionScenario([transport])
        let model = chat.makeModel()
        let visit = await model.open(over: transport)
        let send = Task { await model.send("hi") }
        await chat.clock.sleeps.wait(for: 1)

        chat.clock.advance(by: .milliseconds(9900))
        await settle()
        #expect(chat.clock.sleeping == 1)
        #expect(model.bubbles.map(\.status) == [.sending])
        #expect(model.error == nil)

        switch silence {
        case .noReceipt: chat.clock.advance(by: .milliseconds(100))
        case .lostConnection: transport.drop()
        }
        await send.value

        #expect(model.bubbles.map(\.status) == [.failed])
        #expect(try chat.storedStatuses() == [.failed])
        #expect(model.error == (silence == .noReceipt ? Self.sendError : Self.connectError))
        #expect(chat.clock.sleeping < 1)
        visit.cancel()
    }

    @Test("spec:message-history/leaving-the-chat-does-not-fail-a-message", arguments: [true, false])
    func leavingTheChat_keepsWaitingForTheReceipt(isAccepted: Bool) async throws {
        let transport = ScriptedTransport(receipt: nil)
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        let send = try chat.send("m1", over: connection)
        await chat.clock.sleeps.wait(for: 1)

        connection.leave()
        await #expect(throws: CancellationError.self) { try await visit.value }
        await settle()
        #expect(try chat.storedStatuses() == [.sending])
        #expect(transport.disconnects.isEmpty)

        transport.answer("m1", isAccepted ? .accepted : .rejected)
        await send.value

        #expect(try chat.storedStatuses() == [isAccepted ? .sent : .failed])
        await transport.disconnects.wait(for: 1)
    }

    /// Without this the connection would stay open for good.
    @Test func noReceiptAfterLeaving_failsTheMessage_andDisconnects() async throws {
        let transport = ScriptedTransport(receipt: nil)
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        let send = try chat.send("m1", over: connection)
        await chat.clock.sleeps.wait(for: 1)
        connection.leave()
        await #expect(throws: CancellationError.self) { try await visit.value }

        chat.clock.advance(by: .seconds(10))
        await send.value

        #expect(try chat.storedStatuses() == [.failed])
        await transport.disconnects.wait(for: 1)
    }

    /// The bubble moves on in the chat opened meanwhile, not only in the store.
    @Test func chatOpenedAgainWhileWaiting_showsTheResult() async throws {
        let transport = ScriptedTransport(receipt: nil)
        let chat = try ConnectionScenario([transport])
        let left = chat.makeModel()
        let visit = await left.open(over: transport)
        let send = Task { await left.send("hi") }
        await chat.clock.sleeps.wait(for: 1)
        visit.cancel()
        await visit.value

        let opened = chat.makeModel()
        let nextVisit = Task { await opened.start() }
        await waitUntil { !opened.bubbles.isEmpty }
        #expect(opened.bubbles.map(\.status) == [.sending])
        transport.answer(try #require(transport.sent.first?.messageId), .accepted)
        await send.value

        #expect(opened.bubbles.map(\.status) == [.sent])
        #expect(opened.error == nil)
        nextVisit.cancel()
    }

    // MARK: - Timing

    /// The server can answer before the socket says that the message is out, or that it is not.
    @Test(arguments: [true, false])
    func receiptBeforeTheWriteEnds_counts(writeFails: Bool) async throws {
        let transport = ScriptedTransport(holdsFirstSend: true, receipt: nil)
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        var reports: [MessageStatus] = []
        connection.onStatus = { _, status in reports.append(status) }
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        let send = try chat.send("m1", over: connection)
        await transport.writes.wait(for: 1)

        transport.answer("m1", .accepted)
        await transport.reads.wait(for: 2)
        #expect(try chat.storedStatuses() == [.sent])

        transport.failsSends = writeFails
        transport.release()
        await send.value
        await settle()

        #expect(reports == [.sent])
        #expect(try chat.storedStatuses() == [.sent])
        #expect(chat.clock.sleeps.isEmpty)
        visit.cancel()
    }

    /// A slow write does not use up the server's 10 seconds.
    @Test func deadline_runsFromTheEndOfTheWrite() async throws {
        let transport = ScriptedTransport(holdsFirstSend: true, receipt: nil)
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        let send = try chat.send("m1", over: connection)
        await transport.writes.wait(for: 1)

        chat.clock.advance(by: .seconds(60))
        transport.release()
        await chat.clock.sleeps.wait(for: 1)
        chat.clock.advance(by: .milliseconds(9900))
        #expect(chat.clock.sleeping == 1)
        #expect(try chat.storedStatuses() == [.sending])

        chat.clock.advance(by: .milliseconds(100))
        await send.value
        #expect(try chat.storedStatuses() == [.failed])
        visit.cancel()
    }

    /// Whether they were sent once connected, or held back until then.
    @Test(arguments: [true, false])
    func severalWaiting_goOutWithoutWaiting_andEachHasItsOwnDeadline(whileConnecting: Bool) async throws {
        let transport = ScriptedTransport(holdsFirst: whileConnecting, receipt: nil)
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await (whileConnecting ? transport.attempts : transport.opened).wait(for: 1)
        var sends = [try chat.send("m1", over: connection), try chat.send("m2", over: connection)]
        await settle()
        transport.release()
        await chat.clock.sleeps.wait(for: 2)
        chat.clock.advance(by: .seconds(4))
        sends.append(try chat.send("m3", over: connection))
        await chat.clock.sleeps.wait(for: 3)
        #expect(transport.sent.map(\.messageId) == ["m1", "m2", "m3"])

        transport.answer("m2", .accepted)
        await sends[1].value
        #expect(try chat.storedStatuses() == [.sending, .sent, .sending])
        chat.clock.advance(by: .seconds(6))
        await sends[0].value
        #expect(try chat.storedStatuses() == [.failed, .sent, .sending])
        chat.clock.advance(by: .seconds(4))
        await sends[2].value
        #expect(try chat.storedStatuses() == [.failed, .sent, .failed])
        visit.cancel()
    }

    // MARK: - Background time

    /// Leaving the app leaves the chat open, so the time is asked for as soon as there is a message, not on leaving.
    @Test(arguments: [true, false])
    func waitingMessage_holdsBackgroundTime_untilAnswered(leavesTheChat: Bool) async throws {
        let transport = ScriptedTransport(holdsFirst: true, receipt: nil)
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.attempts.wait(for: 1)
        #expect(chat.background.started.isEmpty)

        let sends = [try chat.send("m1", over: connection), try chat.send("m2", over: connection)]
        await chat.background.started.wait(for: 1)
        transport.release()
        await chat.clock.sleeps.wait(for: 2)
        if leavesTheChat {
            connection.leave()
            await #expect(throws: CancellationError.self) { try await visit.value }
        }
        transport.answer("m1", .accepted)
        await sends[0].value
        await settle()
        #expect(chat.background.ended.isEmpty)

        transport.holdsDisconnect = true
        transport.answer("m2", .accepted)
        if leavesTheChat {
            await transport.disconnects.wait(for: 1)
            await settle()
            #expect(chat.background.ended.isEmpty)
            transport.release()
        }
        await chat.background.ended.wait(for: 1)

        #expect(chat.background.started.count == 1)
        #expect(transport.disconnects.count == (leavesTheChat ? 1 : 0))
        transport.holdsDisconnect = false
        for send in sends { await send.value }
        visit.cancel()
    }
}
