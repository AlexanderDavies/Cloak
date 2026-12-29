import Foundation
import Testing
@testable import Cloak

/// A chat's connection, which outlives the screen while messages are still being sent.
@Suite(.timeLimit(.minutes(1))) @MainActor struct ChatConnectionTests {
    @Test("spec:messaging/envelope-names-the-recipient-s-key")
    func envelope_namesTheKeyItWasMadeFor() async throws {
        let keys = [Data(repeating: 5, count: 33), Data(repeating: 9, count: 33)]
        let transport = ScriptedTransport()
        let chat = try ConnectionScenario([transport], crypto: KeyedCrypto(keys))
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)

        await (try chat.send("m1", over: connection)).value
        await (try chat.send("m2", over: connection)).value

        #expect(transport.sent.map(\.messageId) == ["m1", "m2"])
        #expect(transport.sent.map(\.toIdentityKey) == keys.map { $0.base64EncodedString() })
        visit.cancel()
    }

    // MARK: - Leaving

    enum Stage: CaseIterable { case connecting, fetchingKeys, writing }

    @Test(arguments: Stage.allCases)
    func leftWhileSending_finishesTheSend_thenDisconnects(stage: Stage) async throws {
        let transport = ScriptedTransport(holdsFirst: stage == .connecting, holdsFirstSend: stage == .writing)
        let chat = try ConnectionScenario([transport], hasSession: stage != .fetchingKeys)
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await (stage == .connecting ? transport.attempts : transport.opened).wait(for: 1)
        let send = try chat.send("m1", over: connection)
        switch stage {
        case .connecting: await settle()
        case .fetchingKeys: await chat.bundles.fetches.wait(for: 1)
        case .writing: await transport.writes.wait(for: 1)
        }

        connection.leave()

        await #expect(throws: CancellationError.self) { try await visit.value }
        await settle()
        #expect(transport.disconnects.isEmpty)
        #expect(try chat.storedStatuses() == [.sending])

        chat.bundles.release()
        transport.release()
        await send.value

        #expect(transport.sent.map(\.messageId) == ["m1"])
        #expect(try chat.storedStatuses() == [.sent])
        await transport.disconnects.wait(for: 1)
    }

    @Test func leftWithNothingWaiting_disconnectsAtOnce() async throws {
        let transport = ScriptedTransport()
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)

        connection.leave()

        await transport.disconnects.wait(for: 1)
        await transport.readingEnded.wait(for: 1)
        await #expect(throws: CancellationError.self) { try await visit.value }
        #expect(chat.background.started.isEmpty)
        #expect(chat.connection() !== connection)
    }

    /// The view's task ending is how the app learns that the user left.
    @Test func cancelledRun_countsAsLeaving() async throws {
        let transport = ScriptedTransport(holdsFirstSend: true)
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        let send = try chat.send("m1", over: connection)
        await transport.writes.wait(for: 1)

        visit.cancel()

        await #expect(throws: CancellationError.self) { try await visit.value }
        await settle()
        #expect(transport.disconnects.isEmpty)
        transport.release()
        await send.value
        #expect(try chat.storedStatuses() == [.sent])
        await transport.disconnects.wait(for: 1)
    }

    /// Left, opened and left again while one message is on its way: one stretch of background time covers it, and the
    /// connection is closed before that ends.
    @Test func workAfterLeaving_runsInOneStretchOfBackgroundTime() async throws {
        let transport = ScriptedTransport(holdsFirstSend: true)
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        for visitNumber in 1...2 {
            let visit = Task { try await connection.run() }
            await transport.opened.wait(for: 1)
            if visitNumber == 1 {
                _ = try chat.send("m1", over: connection)
                await transport.writes.wait(for: 1)
            }
            await settle()
            connection.leave()
            await #expect(throws: CancellationError.self) { try await visit.value }
            await chat.background.started.wait(for: 1)
        }
        #expect(chat.background.ended.isEmpty)

        transport.holdsDisconnect = true
        transport.release()
        await transport.disconnects.wait(for: 1)
        await settle()
        #expect(chat.background.ended.isEmpty)

        transport.release()
        await chat.background.ended.wait(for: 1)

        #expect(chat.background.started.count == 1)
        #expect(transport.disconnects.count == 1)
        #expect(try chat.storedStatuses() == [.sent])
    }

    @Test func connectionFailsAfterLeaving_failsTheWaitingMessages() async throws {
        let transport = ScriptedTransport(failures: 1, holdsFirst: true)
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.attempts.wait(for: 1)
        let sends = [try chat.send("m1", over: connection), try chat.send("m2", over: connection)]
        await settle()
        connection.leave()
        await #expect(throws: CancellationError.self) { try await visit.value }

        transport.release()
        for send in sends { await send.value }

        #expect(try chat.storedStatuses() == [.failed, .failed])
        #expect(transport.writes.isEmpty)
        await chat.background.ended.wait(for: 1)
        #expect(chat.connection() !== connection)
    }

    /// The next backlog sync collects it, which it could not do once the key is used.
    @Test func messageArrivingAfterLeaving_isNotDecrypted() async throws {
        let transport = ScriptedTransport(holdsFirstSend: true)
        let chat = try ConnectionScenario([transport])
        let left = chat.makeModel()
        let visit = Task { await left.start() }
        await transport.reads.wait(for: 1)
        let send = Task { await left.send("hi") }
        await transport.writes.wait(for: 1)
        visit.cancel()
        await visit.value

        transport.deliver(try inbound("late"))
        await transport.reads.wait(for: 2)

        #expect(chat.receiver.received == 0)
        #expect(try !chat.repository.contains(messageId: "late"))
        #expect(left.error == nil)

        // Opened again over the same connection, the chat receives what comes from then on.
        let opened = chat.makeModel()
        let nextVisit = Task { await opened.start() }
        await settle()
        transport.deliver(try inbound("next"))
        await transport.reads.wait(for: 3)
        #expect(try chat.repository.contains(messageId: "next"))
        transport.release()
        await send.value
        nextVisit.cancel()
    }

    // MARK: - Opening again

    @Test func openedAgainWhileFinishing_getsTheSameConnection() async throws {
        let transport = ScriptedTransport(holdsFirstSend: true)
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        var oldReports: [MessageStatus] = []
        var newReports: [MessageStatus] = []
        connection.onStatus = { _, status in oldReports.append(status) }
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        let send = try chat.send("m1", over: connection)
        await transport.writes.wait(for: 1)
        connection.leave()
        await #expect(throws: CancellationError.self) { try await visit.value }

        let again = chat.connection()
        #expect(again === connection)
        again.onStatus = { _, status in newReports.append(status) }
        let nextVisit = Task { try await again.run() }
        await settle()
        transport.release()
        await send.value
        await (try chat.send("m2", over: again)).value

        #expect(oldReports.isEmpty)
        #expect(newReports == [.sent, .sent])
        #expect(transport.attempts.count == 1)
        await settle()
        #expect(transport.disconnects.isEmpty)

        nextVisit.cancel()
        await transport.disconnects.wait(for: 1)
        #expect(chat.connection() !== connection)
    }

    /// The old view's task is cancelled before the new chat takes over, but the connection hears of it after.
    @Test func oldVisitEndingLate_keepsTheConnectionForTheNewOne() async throws {
        let transport = ScriptedTransport()
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        let old = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        let sendFromNewChat = Task {
            await settle()
            await (try chat.send("m1", over: connection)).value
            #expect(try chat.storedStatuses() == [.sent])
            #expect(transport.disconnects.isEmpty)
            #expect(chat.connection() === connection)
            connection.leave()
        }

        old.cancel()
        await #expect(throws: CancellationError.self) { try await connection.run() }

        try await sendFromNewChat.value
        await #expect(throws: CancellationError.self) { try await old.value }
    }

    /// The bubble moves on in the chat opened meanwhile, not only in the store.
    @Test func chatOpenedAgainWhileSending_showsTheResult() async throws {
        let transport = ScriptedTransport(holdsFirstSend: true)
        let chat = try ConnectionScenario([transport])
        let left = chat.makeModel()
        let visit = Task { await left.start() }
        await transport.opened.wait(for: 1)
        let send = Task { await left.send("hi") }
        await transport.writes.wait(for: 1)
        visit.cancel()
        await visit.value

        let opened = chat.makeModel()
        let nextVisit = Task { await opened.start() }
        await waitUntil { !opened.bubbles.isEmpty }
        #expect(opened.bubbles.map(\.status) == [.sending])
        transport.release()
        await send.value

        #expect(opened.bubbles.map(\.status) == [.sent])
        #expect(opened.error == nil)
        nextVisit.cancel()
        await nextVisit.value
    }

    @Test func lostConnection_isReported_andForgotten() async throws {
        let transport = ScriptedTransport()
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)

        transport.drop()

        await #expect(throws: URLError.self) { try await visit.value }
        #expect(connection.hasEnded)
        #expect(chat.connection() !== connection)
        await transport.disconnects.wait(for: 1)
    }

    private func inbound(_ text: String) throws -> MessageEnvelope {
        let content = try MessageContent(sentAt: Date(timeIntervalSince1970: 20), text: text).serialized()
        return MessageEnvelope(
            messageId: text, toSub: "alice", toDeviceId: 1, fromDeviceId: 1, messageType: .normal,
            conversationId: "c", ciphertext: content.base64EncodedString(), fromSub: "bob")
    }
}
