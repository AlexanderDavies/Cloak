/// How long to wait before trying again: 1, 2, 4, 8, 16 and then 30 seconds, each shortened by a little jitter so that
/// many devices do not come back at once.
struct Backoff: Sendable {
    private static let longest = 30

    private let jitter: @Sendable () -> Double
    private var seconds = 1

    /// - Parameter jitter: 0.8 to 1.0, multiplied into each wait.
    init(jitter: @escaping @Sendable () -> Double) {
        self.jitter = jitter
    }

    mutating func next() -> Duration {
        let wait = Duration.seconds(Double(seconds) * jitter())
        seconds = min(seconds * 2, Self.longest)
        return wait
    }

    mutating func reset() { seconds = 1 }
}
