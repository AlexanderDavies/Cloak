/// Holds messages back while they cannot go out, then lets them go one at a time, in the order they were sent.
@MainActor
final class SendQueue {
    private var isHeld = false
    /// The messages held back, oldest first, each waiting for its turn to go out.
    private var waiting: [CheckedContinuation<Void, any Error>] = []
    /// Whether a message that waited is going out now, so the next one waits for it.
    private var isSendingWaiting = false

    func hold() { isHeld = true }

    func release() {
        isHeld = false
        if !isSendingWaiting { sendNextWaiting() }
    }

    /// Fails every message held back, as its connection has ended. Later ones are not held, not even behind one that
    /// is still going out.
    func fail(with error: any Error) {
        isHeld = false
        isSendingWaiting = false
        let failed = waiting
        waiting = []
        for message in failed { message.resume(throwing: error) }
    }

    /// Runs `deliver` at once, or, while messages are held back, after the release and the messages sent before it.
    /// Those run one at a time, so they are encrypted and sent in order. Throws without running it when they fail.
    func run(_ deliver: () async throws -> Void) async throws {
        guard isHeld || isSendingWaiting else { return try await deliver() }
        try await withCheckedThrowingContinuation { waiting.append($0) }
        defer { sendNextWaiting() }
        try await deliver()
    }

    private func sendNextWaiting() {
        isSendingWaiting = !isHeld && !waiting.isEmpty
        if isSendingWaiting { waiting.removeFirst().resume() }
    }
}
