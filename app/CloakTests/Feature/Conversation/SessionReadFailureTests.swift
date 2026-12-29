import Foundation
import GRDB
import Testing
@testable import Cloak

/// The stored session with Bob cannot be read for a moment. That is not the same as having none.
@Suite(.timeLimit(.minutes(1))) @MainActor struct SessionReadFailureTests {
    private func hideSessions(of install: Install) throws {
        try install.database.write { try $0.execute(sql: "ALTER TABLE session RENAME TO hidden_session") }
    }

    private func showSessions(of install: Install) throws {
        try install.database.write { try $0.execute(sql: "ALTER TABLE hidden_session RENAME TO session") }
    }

    @Test func unreadableSession_isAnError_notAMissingSession() throws {
        let alice = try Install.chattingPair().alice
        try hideSessions(of: alice)

        #expect(throws: DatabaseError.self) {
            try alice.establisher.hasSession(recipientSub: "bob", deviceId: 1)
        }

        try showSessions(of: alice)
        #expect(try alice.establisher.hasSession(recipientSub: "bob", deviceId: 1))
        #expect(try !alice.establisher.hasSession(recipientSub: "carol", deviceId: 1))
    }

    @Test func unreadableSession_isAFailedTry_andKeepsTheSession() async throws {
        let chat = try KeyChangeQueue()
        let before = try chat.alice.trustState(of: "bob")
        try hideSessions(of: chat.alice)

        let id = try chat.test.add("m1")
        await chat.test.queue.currentTry(to: "bob")?.value

        #expect(try chat.test.tries(id) == 1)
        #expect(chat.server.fetches.isEmpty)
        #expect(chat.test.link.writes.isEmpty)
        try showSessions(of: chat.alice)
        #expect(try chat.alice.trustState(of: "bob") == before)

        await chat.test.waitUntilAsleep()
        chat.test.clock.advance(by: .seconds(10))
        await chat.test.wait(for: "m1 sent")

        #expect(chat.server.fetches.isEmpty)
        #expect(try chat.server.openStored() == ["m1"])
    }
}
