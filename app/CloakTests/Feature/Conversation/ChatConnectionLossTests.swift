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
        #expect(left.error == "Your message couldn't be sent.")

        // What was held comes through after all: the user has seen the message fail, so it stays failed.
        chat.bundles.release()
        transport.release()
        await send.value
        #expect(try chat.storedStatuses() == [.failed])
        #expect(opened.bubbles.map(\.status) == [.failed])
        nextVisit.cancel()
        await nextVisit.value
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
}
