import Foundation
import Testing
@testable import Cloak

@Suite struct FirstResultTests {
    @Test func resultBeforeWaiter_isKeptForTheWaiter() async {
        let first = FirstResult()
        first.set(.failure(URLError(.cancelled)))

        await #expect(throws: URLError(.cancelled)) {
            try await withCheckedThrowingContinuation { first.deliver(to: $0) }
        }
    }

    @Test func waiterBeforeResult_getsTheResult() async {
        let first = FirstResult()

        await #expect(throws: URLError(.timedOut)) {
            try await withCheckedThrowingContinuation { waiter in
                first.deliver(to: waiter)
                first.set(.failure(URLError(.timedOut)))
            }
        }
    }

    /// Resuming the waiter twice would crash.
    @Test func secondResult_afterTheWaiter_isIgnored() async throws {
        let first = FirstResult()

        try await withCheckedThrowingContinuation { waiter in
            first.deliver(to: waiter)
            first.set(.success(()))
            first.set(.failure(URLError(.networkConnectionLost)))
        }
    }

    @Test func secondResult_beforeTheWaiter_isIgnored() async throws {
        let first = FirstResult()
        first.set(.success(()))
        first.set(.failure(URLError(.networkConnectionLost)))

        try await withCheckedThrowingContinuation { first.deliver(to: $0) }
    }
}
