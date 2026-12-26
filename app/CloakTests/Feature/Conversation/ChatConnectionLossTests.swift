import Foundation
import Testing
@testable import Cloak

/// What happens to a message part-way out when its connection is lost. The suite itself is in
/// `ChatConnectionTests.swift`; these are apart to keep it within the length limit.
extension ChatConnectionTests {
    /// The fetch or write is still held when the chat is opened again, so nothing else can report the result later.
    @Test(arguments: [Stage.fetchingKeys, .writing])
    func connectionLostWhileSending_reopenedChatShowsTheMessageFailed(stage: Stage) async throws {
        let transport = ScriptedTransport(holdsFirstSend: stage == .writing)
        let chat = try ConnectionScenario([transport], hasSession: stage != .fetchingKeys)
        let left = chat.makeModel()
        let visit = Task { await left.start() }
        await transport.opened.wait(for: 1)
        let send = Task { await left.send("hi") }
        await (stage == .writing ? transport.writes : chat.bundles.fetches).wait(for: 1)

        transport.drop()
        await visit.value
        let opened = chat.makeModel()
        let nextVisit = Task { await opened.start() }
        await waitUntil { !opened.bubbles.isEmpty }

        #expect(opened.bubbles.map(\.status) == [.failed])
        #expect(try chat.storedStatuses() == [.failed])
        #expect(left.bubbles.map(\.status) == [.failed])
        #expect(left.error == "Couldn't connect for new messages. Reopen the conversation to retry.")

        // What was held comes through after all: the user has seen the message fail, so it stays failed.
        chat.bundles.release()
        transport.release()
        await send.value
        #expect(try chat.storedStatuses() == [.failed])
        #expect(opened.bubbles.map(\.status) == [.failed])
        nextVisit.cancel()
        await nextVisit.value
    }

    /// Whichever comes first, reopening the chat is what helps.
    @Test(arguments: [true, false])
    func messageFailsAndConnectionEnds_inEitherOrder_adviceToReopenStays(messageFailsFirst: Bool) async throws {
        let transport = ScriptedTransport(failsSends: true)
        let chat = try ConnectionScenario([transport])
        let model = chat.makeModel()
        let visit = await model.open(over: transport)

        if messageFailsFirst {
            await model.send("hi")
            #expect(model.error == "Your message couldn't be sent.")
        }
        transport.drop()
        await visit.value
        if !messageFailsFirst { await model.send("hi") }

        #expect(model.bubbles.map(\.status) == [.failed])
        #expect(model.error == "Couldn't connect for new messages. Reopen the conversation to retry.")
    }

    /// It has no bubble to say so.
    @Test func messageNotSavedAfterTheConnectionIsLost_showsTheSendError() async throws {
        let transport = ScriptedTransport()
        let model = ChatThreadViewModel(
            recipient: ResolvedRecipient(sub: "bob", deviceId: 1), myDeviceId: 1,
            repository: FlakySaveRepository(wrapping: try WatchedRepository(), failures: 1), mySub: "alice",
            bundleClient: UnreachableBundleClient(), establisher: FixedSessions(exists: true),
            crypto: ReadableCrypto(), transport: transport, tokens: FakeAccessTokens())
        let visit = await model.open(over: transport)
        transport.drop()
        await visit.value

        await model.send("hi")

        #expect(model.bubbles.isEmpty)
        #expect(model.error == "Your message couldn't be sent.")
    }

    /// It could replace a session that the chat's new connection has just set up.
    @Test func keysArrivingAfterTheConnectionIsLost_setUpNoSession() async throws {
        let transport = ScriptedTransport()
        let chat = try ConnectionScenario([transport], hasSession: false)
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        let send = try chat.send("m1", over: connection)
        await chat.bundles.fetches.wait(for: 1)
        transport.drop()
        await #expect(throws: URLError.self) { try await visit.value }

        chat.bundles.release()
        await send.value

        #expect(chat.sessions.established == 0)
        #expect(transport.sent.isEmpty)
        #expect(try chat.storedStatuses() == [.failed])
    }

    @Test func connectionLostAfterLeaving_failsTheMessage_andEndsBackgroundTime() async throws {
        let transport = ScriptedTransport()
        let chat = try ConnectionScenario([transport], hasSession: false)
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        let send = try chat.send("m1", over: connection)
        await chat.bundles.fetches.wait(for: 1)
        connection.leave()
        await #expect(throws: CancellationError.self) { try await visit.value }

        transport.drop()
        await chat.background.ended.wait(for: 1)

        #expect(chat.background.ended.count == 1)
        #expect(try chat.storedStatuses() == [.failed])
        #expect(chat.connection() !== connection)
        chat.bundles.release()
        await send.value
    }

    /// The log says why a message failed, so it leaves out one that had failed with its connection before.
    @Test(arguments: [Stage.fetchingKeys, .writing])
    func sendEndingWithAnError_isLoggedOnlyWhenItFailsTheMessage(stage: Stage) async throws {
        let transport = ScriptedTransport(failsSends: true)
        let chat = try ConnectionScenario([transport], hasSession: stage != .fetchingKeys)
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        let messageId = UUID().uuidString.lowercased()
        let start = Date()

        let send = try chat.send(messageId, over: connection)
        if stage == .fetchingKeys {
            await chat.bundles.fetches.wait(for: 1)
            transport.drop()
            await #expect(throws: URLError.self) { try await visit.value }
            chat.bundles.release()
        }
        await send.value

        #expect(try chat.storedStatuses() == [.failed])
        let failures = try logged(category: "conversation", since: start)
            .filter { $0.hasPrefix("Send failed messageId=\(messageId)") }
        #expect(failures.count == (stage == .writing ? 1 : 0))
        visit.cancel()
    }

    /// The server refused the token, and the user leaves before the new one is there.
    @Test(arguments: [true, false])
    func leftDuringTheRenewal_opensOnlyForAWaitingMessage(hasMessage: Bool) async throws {
        let transport = ScriptedTransport(refusing: ["old"])
        let tokens = HeldRenewal()
        let chat = try ConnectionScenario([transport], tokens: tokens)
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await tokens.renewals.wait(for: 1)
        let send = hasMessage ? try chat.send("m1", over: connection) : nil
        await settle()

        connection.leave()
        await #expect(throws: CancellationError.self) { try await visit.value }
        await settle()
        #expect(transport.disconnects.isEmpty == hasMessage)
        #expect(connection.hasEnded == !hasMessage)

        tokens.release()
        await tokens.renewed.wait(for: 1)
        await send?.value
        // What follows the renewal goes back and forth between the main actor and the global executor.
        for _ in 1...20 { await Task.detached {}.value }

        #expect(try chat.storedStatuses() == (hasMessage ? [.sent] : []))
        #expect(transport.opened.count == (hasMessage ? 1 : 0))
        await transport.disconnects.wait(for: 1)
        #expect(connection.hasEnded)
        #expect(chat.connection() !== connection)
    }

    /// Fetching them would use up a one-time prekey for a message that cannot go out.
    @Test func sendAfterTheConnectionIsLost_fetchesNoKeys() async throws {
        let transport = ScriptedTransport()
        let chat = try ConnectionScenario([transport], hasSession: false)
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        transport.drop()
        await #expect(throws: URLError.self) { try await visit.value }

        let send = try chat.send("m1", over: connection)
        await settle()
        #expect(chat.bundles.fetches.isEmpty)
        #expect(try chat.storedStatuses() == [.failed])
        chat.bundles.release()
        await send.value
    }

    /// Nobody reads the receipt any more, so it fails at once even if the transport takes it.
    @Test func messageWrittenAfterTheConnectionIsLost_failsAtOnce() async throws {
        let transport = ScriptedTransport()
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        transport.drop()
        await #expect(throws: URLError.self) { try await visit.value }

        await (try chat.send("m1", over: connection)).value

        #expect(try chat.storedStatuses() == [.failed])
        #expect(chat.clock.sleeps.isEmpty)
    }

    /// The abandoned message still has its turn: it is waiting for keys that may take long to come, or never do.
    @Test func sendAfterTheConnectionIsLost_doesNotWaitForAnAbandonedMessage() async throws {
        let transport = ScriptedTransport(holdsFirst: true)
        let chat = try ConnectionScenario([transport], hasSession: false)
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.attempts.wait(for: 1)
        let abandoned = try chat.send("m1", over: connection)
        await settle()
        transport.release()
        await chat.bundles.fetches.wait(for: 1)
        transport.drop()
        await #expect(throws: URLError.self) { try await visit.value }

        await (try chat.send("m2", over: connection)).value

        #expect(try chat.storedStatuses() == [.failed, .failed])
        #expect(chat.bundles.fetches.count == 1)
        chat.bundles.release()
        await abandoned.value
    }

    /// Signing out closes the database next, so the waiting message has to be stored as failed by the time this
    /// returns.
    @Test func endAll_closesOpenAndLeftConnections() async throws {
        let unanswered = ScriptedTransport(receipt: nil)
        let idle = ScriptedTransport()
        let chat = try ConnectionScenario([unanswered, idle])
        let carol = ResolvedRecipient(sub: "carol", deviceId: 1)
        let left = chat.connection()
        let leftVisit = Task { try await left.run() }
        await unanswered.opened.wait(for: 1)
        let send = try chat.send("m1", over: left)
        await unanswered.writes.wait(for: 1)
        left.leave()
        await #expect(throws: CancellationError.self) { try await leftVisit.value }
        let open = chat.connections.connection(for: carol)
        let openVisit = Task { try await open.run() }
        await idle.opened.wait(for: 1)

        chat.connections.endAll()

        #expect(left.hasEnded)
        #expect(open.hasEnded)
        #expect(try chat.storedStatuses() == [.failed])
        await unanswered.disconnects.wait(for: 1)
        await idle.disconnects.wait(for: 1)
        #expect(chat.connection() !== left)
        #expect(chat.connections.connection(for: carol) !== open)
        await #expect(throws: CancellationError.self) { try await openVisit.value }
        await send.value
    }

    /// The user asked for it, so the open chat has no failure to show.
    @Test func close_doesNotReportAFailureToTheOpenChat() async throws {
        let transport = ScriptedTransport()
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        var failures = 0
        connection.onFailure = { failures += 1 }
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)

        connection.close()

        await #expect(throws: CancellationError.self) { try await visit.value }
        #expect(failures == 0)
        #expect(connection.hasEnded)
        await transport.disconnects.wait(for: 1)
    }

    @Test func close_withAMessageWaitingForItsReceipt_storesItAsFailed_andReportsNoFailure() async throws {
        let transport = ScriptedTransport(receipt: nil)
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        var failures = 0
        connection.onFailure = { failures += 1 }
        let visit = Task { try await connection.run() }
        await transport.opened.wait(for: 1)
        let send = try chat.send("m1", over: connection)
        await transport.writes.wait(for: 1)

        connection.close()

        #expect(try chat.storedStatuses() == [.failed])
        #expect(failures == 0)
        await #expect(throws: CancellationError.self) { try await visit.value }
        await send.value
    }

    @Test func messagesSentWhileConnecting_areWrittenOneAtATime() async throws {
        let transport = ScriptedTransport(holdsFirst: true, holdsFirstSend: true)
        let chat = try ConnectionScenario([transport])
        let connection = chat.connection()
        let visit = Task { try await connection.run() }
        await transport.attempts.wait(for: 1)
        let sends = [try chat.send("m1", over: connection), try chat.send("m2", over: connection)]
        await settle()
        transport.release()
        await transport.writes.wait(for: 1)
        await settle()
        #expect(transport.writes.count == 1)

        transport.release()
        for send in sends { await send.value }

        #expect(transport.sent.map(\.messageId) == ["m1", "m2"])
        visit.cancel()
    }
}
