import Testing
@testable import Cloak

@Suite struct BackoffTests {
    @Test func next_doublesFromOneSecondUpToThirty() {
        var backoff = Backoff(jitter: { 1 })

        let waits = (1...7).map { _ in backoff.next() }

        #expect(waits == [1, 2, 4, 8, 16, 30, 30].map { Duration.seconds($0) })
    }

    @Test func next_isShortenedByTheJitter() {
        var backoff = Backoff(jitter: { 0.8 })

        _ = backoff.next()

        #expect(backoff.next() == .seconds(1.6))
    }

    @Test func reset_startsAgainAtOneSecond() {
        var backoff = Backoff(jitter: { 1 })
        _ = backoff.next()
        _ = backoff.next()

        backoff.reset()

        #expect(backoff.next() == .seconds(1))
    }
}
