import Foundation
import GRDB
import os
import Testing
@testable import Cloak

/// The steps of a sign-out on fakes; ``SignOutFlowTests`` runs them on the real database and Keychain.
@Suite(.timeLimit(.minutes(1))) @MainActor struct SignOutTests {
    @Test func run_deletesTheKeyFirst_andTheDataLast() async throws {
        let steps = Steps(signIns: FakeSignInStore(saved: .fake(sub: "alice")))

        #expect(try await steps.makeSignOut().run())

        #expect(steps.taken == ["key, signed in", "connections, signed out", "data, signed out"])
    }

    @Test func undeletableData_isLogged_andStillSignsOut() async throws {
        let steps = Steps(signIns: FakeSignInStore(), dataError: DatabaseError(resultCode: .SQLITE_BUSY))
        let start = Date()

        #expect(try await steps.makeSignOut().run())

        let messages = try logged(category: "app", since: start)
        #expect(messages.contains("Local data not deleted sqlite code=5"))
    }

    @Test func runTwiceAtOnce_onlyOneSignsOut() async throws {
        let steps = Steps(signIns: FakeSignInStore())
        let signOut = steps.makeSignOut()

        async let first = signOut.run()
        async let second = signOut.run()
        let results = try await [first, second]

        #expect(results.filter { $0 }.count == 1)
        #expect(steps.taken.count == 3)
    }
}

/// Records each step, with whether the saved sign-in was still there.
private final class Steps: LocalDataErasing {
    private let signIns: FakeSignInStore
    private let dataError: DatabaseError?
    private let recorded = OSAllocatedUnfairLock(initialState: [String]())

    init(signIns: FakeSignInStore, dataError: DatabaseError? = nil) {
        self.signIns = signIns
        self.dataError = dataError
    }

    var taken: [String] { recorded.withLock { $0 } }

    func deleteKey() { record("key") }

    func deleteData() throws {
        record("data")
        if let dataError { throw dataError }
    }

    private func record(_ step: String) {
        let state = signIns.saved == nil ? "signed out" : "signed in"
        recorded.withLock { $0.append("\(step), \(state)") }
    }

    @MainActor
    func makeSignOut() -> SignOut {
        let session = SignInSession(
            service: FakeTokenService(), store: signIns, background: FakeBackgroundTime(),
            canSave: { true }, now: { Date() })
        return SignOut(data: self, session: session, endConnections: { self.record("connections") })
    }
}
