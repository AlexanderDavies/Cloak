import Foundation
import Testing
@testable import Cloak

@Suite(.timeLimit(.minutes(1))) @MainActor struct SignOutViewModelTests {
    @Test func confirm_signsOutOnce_evenWhenCalledTwice() async {
        let signOut = FakeSignOut(gated: true)
        let model = SignOutViewModel(signOut: signOut.run)

        let first = Task { await model.confirm() }
        await signOut.calls.wait(for: 1)
        await model.confirm()
        signOut.release()
        await first.value
        await model.confirm()

        #expect(signOut.calls.count == 1)
        #expect(!model.hasFailed)
    }

    @Test func failure_isLoggedByKind() async throws {
        /// No other test uses it, so its line in the log can only be this one's.
        struct SignOutRefusedError: Error, LocalizedError {
            var errorDescription: String? { "contains user@example.com" }
        }
        let model = SignOutViewModel(signOut: { throw SignOutRefusedError() })
        let start = Date()

        await model.confirm()

        #expect(model.hasFailed)
        let messages = try logged(category: "app", since: start)
        #expect(messages.contains("Sign-out failed type=SignOutRefusedError"))
        #expect(!messages.contains { $0.contains("user@example.com") })
    }
}
