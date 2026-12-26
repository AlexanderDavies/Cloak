@testable import Cloak

/// Stands in for signing out of the app: its first `failures` calls throw. When gated, the first call holds until the
/// test calls ``release()``; a later one does not, so that a call too many shows in the count.
@MainActor
final class FakeSignOut {
    let calls = EventCount()
    private var failures: Int
    private var gated: Bool
    private var held: CheckedContinuation<Void, Never>?

    init(failures: Int = 0, gated: Bool = false) {
        self.failures = failures
        self.gated = gated
    }

    func run() async throws {
        if gated {
            gated = false
            await withCheckedContinuation { continuation in
                held = continuation
                calls.record()
            }
        } else {
            calls.record()
        }
        guard failures == 0 else {
            failures -= 1
            throw KeychainSecret.KeychainError.random
        }
    }

    func release() {
        held?.resume()
        held = nil
    }
}
