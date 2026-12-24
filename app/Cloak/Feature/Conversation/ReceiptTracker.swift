/// Knows which messages a connection has written, and times the wait for the server's receipt of each.
@MainActor
final class ReceiptTracker {
    /// Called for a message whose receipt has not come in time.
    var onTimeout: ((String) -> Void)?

    private let timeout: Duration
    private let clock: any Clock<Duration>
    /// The messages whose write was at least begun and that are not known to be accepted, failed ones included.
    private var written: Set<String> = []
    private var deadlines: [String: Task<Void, Never>] = [:]

    init(timeout: Duration, clock: any Clock<Duration>) {
        self.timeout = timeout
        self.clock = clock
    }

    /// Call before the write, whose receipt can arrive before it returns.
    func willWrite(_ messageId: String) { written.insert(messageId) }

    /// Starts the wait for the receipt. Call when the write returns, unless the message has its result already.
    func didWrite(_ messageId: String) { deadlines[messageId] = deadline(for: messageId, on: clock) }

    /// Whether a receipt for the message means anything.
    func expects(_ messageId: String) -> Bool { written.contains(messageId) }

    func accepted(_ messageId: String) { written.remove(messageId) }

    /// The message has its result, so its time no longer counts.
    func stopWaiting(for messageId: String) { deadlines.removeValue(forKey: messageId)?.cancel() }

    private func deadline<C: Clock<Duration>>(for messageId: String, on clock: C) -> Task<Void, Never> {
        let end = clock.now.advanced(by: timeout)
        return Task { [weak self] in
            // Only cancelling ends the sleep early.
            do { try await clock.sleep(until: end, tolerance: nil) } catch { return }
            guard !Task.isCancelled else { return }
            self?.onTimeout?(messageId)
        }
    }
}
