import Foundation
import LibSignalClient
import os
import Testing
@testable import Cloak

/// libsignal stops encrypting in a session that the contact has not answered for 30 days, so it counts as none.
struct SessionAgeTests {
    private static let day: TimeInterval = 24 * 60 * 60

    enum Bob { case silent, answered, wroteFirst }

    /// Alice, with a session set up now.
    private func alice(whenBob behaviour: Bob) throws -> Install {
        if behaviour == .answered { return try Install.chattingPair().alice }
        let (alice, bob) = (try Install("alice"), try Install("bob"))
        if behaviour == .silent {
            try alice.establisher.establishOutbound(with: bob.bundle(), recipientSub: "bob")
        } else {
            try bob.establisher.establishOutbound(with: alice.bundle(), recipientSub: "alice")
            _ = try alice.decrypt(try bob.encrypt("hello", to: "alice"), from: "bob")
        }
        return alice
    }

    /// Asks libsignal itself, so that an update which changes the rule is noticed.
    @Test(arguments: [(Bob.silent, 29.0, true), (.silent, 31, false), (.answered, 400, true), (.wroteFirst, 400, true)])
    func hasSession_isWhetherLibsignalEncrypts(bob: Bob, days: Double, isUsable: Bool) throws {
        let alice = try alice(whenBob: bob)
        let later = Date().addingTimeInterval(days * Self.day)
        let address = alice.establisher.localAddress
        func encrypt() throws {
            _ = try signalEncrypt(
                message: Data("m".utf8), for: ProtocolAddress(name: "bob", deviceId: 1), localAddress: address,
                sessionStore: alice.store, identityStore: alice.store, now: later, context: NullContext())
        }

        if isUsable {
            #expect(throws: Never.self) { try encrypt() }
        } else {
            #expect { try encrypt() } throws: { error in
                if case SignalError.sessionNotFound = error { true } else { false }
            }
        }
        let establisher = SessionEstablisher(store: alice.store, localAddress: address, now: { later })
        #expect(try establisher.hasSession(recipientSub: "bob", deviceId: 1) == isUsable)
    }

    /// Alice's app stays open from the first message on. Encrypting uses the real time, which is that of ``today``.
    @Test("spec:messaging/unanswered-session-gets-new-keys") @MainActor
    func unansweredFor31Days_whileTheAppStaysOpen_getsOneNewSession() async throws {
        let (alice, bob) = (try Install("alice"), try Install("bob"))
        let today = Date()
        let time = OSAllocatedUnfairLock(initialState: today.addingTimeInterval(-31 * Self.day))
        let server = BobsKeys(bob: bob)
        let session = SessionSetup(
            recipient: ResolvedRecipient(sub: "bob", deviceId: 1), bundleClient: server,
            establisher: SessionEstablisher(
                store: alice.store, localAddress: alice.establisher.localAddress, now: { time.withLock { $0 } }),
            tokens: FakeAccessTokens(), backoff: Backoff(jitter: { 1 }))
        _ = try await session.ensure()
        time.withLock { $0 = today.addingTimeInterval(-2 * Self.day) }
        _ = try await session.ensure()
        #expect(server.fetches == 1)

        time.withLock { $0 = today }
        #expect(throws: (any Error).self) { try alice.encrypt("hello", to: "bob") }
        _ = try await session.ensure()
        _ = try await session.ensure()

        #expect(server.fetches == 2)
        #expect(try bob.decrypt(try alice.encrypt("hello", to: "bob"), from: "alice") == "hello")
    }
}

/// The server, which gives each fetch its own one-time prekey.
@MainActor
private final class BobsKeys: PreKeyBundleClient {
    private let bob: Install
    private(set) var fetches = 0

    init(bob: Install) { self.bob = bob }

    func fetchBundle(sub: String, accessToken: String) async throws -> RemotePreKeyBundle {
        defer { fetches += 1 }
        return bob.bundle(oneTimePreKey: fetches)
    }
}
