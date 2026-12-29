import Foundation
import Testing
@testable import Cloak

private typealias Scenario = OutgoingScenario

/// What is written for each message, and when its 10 seconds start.
@Suite(.timeLimit(.minutes(1))) @MainActor struct OutgoingWireTests {
    @Test("spec:messaging/envelope-names-the-recipient-s-key")
    func envelope_namesTheKeyItWasMadeFor() async throws {
        let keys = [Data(repeating: 5, count: 33), Data(repeating: 9, count: 33)]
        let test = try Scenario(keys: .init(
            crypto: KeyedCrypto(keys), bundles: UnreachableBundleClient(), sessions: CountingSessions(exists: true)))
        test.queue.connectionOpened()

        try test.add("m1")
        try test.add("m2")
        await test.wait(for: "m2 sent")

        #expect(test.sentTexts == ["m1", "m2"])
        #expect(test.link.sent.map(\.toIdentityKey) == keys.map { $0.base64EncodedString() })
    }

    /// A slow write does not use up the server's 10 seconds.
    @Test func receiptIsWaitedFor_fromTheEndOfTheWrite() async throws {
        let test = try Scenario()
        test.link.answer = { _ in nil }
        test.link.holds = true
        test.queue.connectionOpened()
        try test.add("m1")
        await test.link.writes.wait(for: 1)
        await test.waitUntilAsleep(1)
        test.clock.advance(by: .seconds(9))
        test.link.holds = false
        test.link.release()
        await test.waitUntilAsleep()

        test.clock.advance(by: .milliseconds(9_999))
        await settle()
        #expect(test.link.checks.isEmpty)
        test.clock.advance(by: .milliseconds(1))
        await test.link.checks.wait(for: 1)

        #expect(test.link.checks.count == 1)
    }

    @Test func refusedKeyFetch_renewsTheToken_andSendsTheMessageOnce() async throws {
        let server = HeldKeyServer()
        let test = try Scenario(keys: .init(
            crypto: ReadableCrypto(), bundles: server, sessions: CountingSessions(exists: false)))
        test.queue.connectionOpened()
        let id = try test.add("m1")
        await server.fetches.wait(for: 1)
        server.answer(with: HTTPStatusError(status: 401))
        await server.fetches.wait(for: 2)
        server.answer()
        await test.wait(for: "m1 sent")

        #expect(server.fetches.count == 2)
        #expect(test.link.sent.map(\.messageId) == [id])
        #expect(test.clock.now.offset == .zero)
    }
}
