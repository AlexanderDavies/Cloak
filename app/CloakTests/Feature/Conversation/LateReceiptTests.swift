import Foundation
import Testing
@testable import Cloak

/// Receipts for messages that already have their result, or that this connection never wrote.
@Suite(.timeLimit(.minutes(1))) @MainActor struct LateReceiptTests {
    private static let sendError = "Your message couldn't be sent."
    private static let openError = "A message couldn't be opened on this device and was skipped."

    enum Failure: CaseIterable { case timeout, write }

    @Test("spec:message-history/late-acceptance-corrects-a-failed-message", arguments: Failure.allCases)
    func lateAcceptance_turnsFailedIntoSent(failure: Failure) async throws {
        let transport = ScriptedTransport(receipt: nil, failsSends: failure == .write)
        let chat = try ConnectionScenario([transport])
        let model = chat.makeModel()
        let visit = await model.open(over: transport)
        let messageId = try await sendAndFail(model, chat, isWritten: failure == .timeout)
        #expect(model.error == Self.sendError)

        transport.answer(messageId, .accepted)
        await transport.reads.wait(for: 2)

        #expect(model.bubbles.map(\.status) == [.sent])
        #expect(try chat.storedStatuses() == [.sent])
        #expect(model.error == nil)
        visit.cancel()
    }

    @Test func lateAcceptance_keepsTheErrorOfALaterFailure() async throws {
        let transport = ScriptedTransport(receipt: nil)
        let chat = try ConnectionScenario([transport])
        let model = chat.makeModel()
        let visit = await model.open(over: transport)
        let first = try await sendAndFail(model, chat)
        _ = try await sendAndFail(model, chat)

        transport.answer(first, .accepted)
        await transport.reads.wait(for: 2)

        #expect(model.bubbles.map(\.status) == [.sent, .failed])
        #expect(model.error == Self.sendError)
        visit.cancel()
    }

    @Test func lateAcceptance_keepsAnErrorOfAnotherKind() async throws {
        let transport = ScriptedTransport(receipt: nil)
        let chat = try ConnectionScenario([transport])
        let model = chat.makeModel()
        let visit = await model.open(over: transport)
        let messageId = try await sendAndFail(model, chat)
        await model.receive(MessageEnvelope(
            messageId: "unreadable", toSub: "alice", toDeviceId: 1, fromDeviceId: 1, messageType: .normal,
            conversationId: "c", ciphertext: "%%%", fromSub: "bob"))

        transport.answer(messageId, .accepted)
        await transport.reads.wait(for: 2)

        #expect(model.bubbles.map(\.status) == [.sent])
        #expect(model.error == Self.openError)
        visit.cancel()
    }

    /// Neither a message of another connection, nor one still waiting for keys, nor one that has its answer.
    @Test func unknownOrRepeatedReceipt_changesNothing() async throws {
        let transport = ScriptedTransport(receipt: nil)
        let chat = try ConnectionScenario([transport], hasSession: false)
        let connection = chat.connection()
        var reports: [String] = []
        connection.onStatus = { messageId, status in reports.append("\(messageId) \(status.rawValue)") }
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        let send = try chat.send("m1", over: connection)
        await chat.bundles.fetches.wait(for: 1)

        transport.answer("unknown", .accepted)
        transport.answer("m1", .accepted)
        await transport.reads.wait(for: 3)
        #expect(reports.isEmpty)
        #expect(try chat.storedStatuses() == [.sending])

        chat.bundles.release()
        await chat.clock.sleeps.wait(for: 1)
        transport.answer("m1", .accepted)
        transport.answer("m1", .accepted)
        transport.answer("m1", .rejected)
        await transport.reads.wait(for: 6)
        await send.value

        #expect(reports == ["m1 sent"])
        #expect(try chat.storedStatuses() == [.sent])
        visit.cancel()
    }

    @Test(arguments: [MessageReceipt.Outcome.rejected, .recipientKeysChanged])
    func lateRefusal_changesNothing(outcome: MessageReceipt.Outcome) async throws {
        let transport = ScriptedTransport(receipt: nil)
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        var reports: [MessageStatus] = []
        connection.onStatus = { _, status in reports.append(status) }
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        let send = try chat.send("m1", over: connection)
        await chat.clock.sleeps.wait(for: 1)
        chat.clock.advance(by: .seconds(10))
        await send.value

        transport.answer("m1", outcome)
        await transport.reads.wait(for: 2)

        #expect(reports == [.failed])
        #expect(try chat.storedStatuses() == [.failed])
        #expect(transport.sent.count == 1)
        visit.cancel()
    }

    /// Sends a message that fails, by its deadline when it is written, and returns its id.
    private func sendAndFail(
        _ model: ChatThreadViewModel, _ chat: ConnectionScenario, isWritten: Bool = true
    ) async throws -> String {
        let sleeps = chat.clock.sleeps.count
        let send = Task { await model.send("hi") }
        if isWritten {
            await chat.clock.sleeps.wait(for: sleeps + 1)
            chat.clock.advance(by: .seconds(10))
        }
        await send.value
        return try #require(model.bubbles.last?.id)
    }
}
