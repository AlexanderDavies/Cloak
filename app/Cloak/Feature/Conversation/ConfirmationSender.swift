import Foundation
import OSLog

/// Sends the server the confirmations that are owed, one request at a time, while the connection is open. What is owed
/// is read from the store before each request, so that one dropped there is never sent again.
@MainActor
final class ConfirmationSender {
    private static let log = Log.logger(category: "conversation")
    private static let batchLimit = 200
    private static let gathering = Duration.seconds(1)

    private let store: any ConfirmationStore
    private let client: any SavedMessagesClient
    private let tokens: any AccessTokens
    private let deviceId: UInt32
    private let clock: any Clock<Duration>
    private var backoff: Backoff
    private var isOpen = false
    private var isEnded = false
    /// The one run through what is owed, while there is one.
    private var run: Task<Void, Never>?
    /// What that run is waiting out, cancelled to cut the wait short.
    private var pause: Task<Void, Never>?

    init(store: any ConfirmationStore, client: any SavedMessagesClient, tokens: any AccessTokens, deviceId: UInt32,
         clock: any Clock<Duration>, backoff: Backoff) {
        self.store = store
        self.client = client
        self.tokens = tokens
        self.deviceId = deviceId
        self.clock = clock
        self.backoff = backoff
    }

    /// Sends at once when the connection opens.
    func connectionChanged(isOpen: Bool) {
        guard isOpen != self.isOpen, !isEnded else { return }
        self.isOpen = isOpen
        pause?.cancel()
        if isOpen { start(after: nil) }
    }

    /// Something was queued. While the connection is closed it is sent when it opens.
    func wake() {
        guard isOpen, !isEnded else { return }
        start(after: Self.gathering)
    }

    /// For good: nothing is sent or removed from the store afterwards.
    func end() {
        isEnded = true
        pause?.cancel()
        run?.cancel()
    }

    /// Does nothing while a run is under way: it reads the store again before it finishes.
    private func start(after delay: Duration?) {
        guard run == nil else { return }
        run = Task {
            if let delay { await wait(delay) }
            await sendWhatIsOwed()
            run = nil
        }
    }

    private func sendWhatIsOwed() async {
        while isOpen, !isEnded {
            do {
                let batch = try store.pending(limit: Self.batchLimit)
                guard !batch.isEmpty else { return }
                try await confirm(batch.map(\.messageId))
                guard !isEnded else { return }
                // One queued again meanwhile stays, and goes in the next request.
                try store.remove(batch)
                backoff.reset()
            } catch {
                guard !isEnded else { return }
                Self.log.error("Confirming failed, to be repeated \(Log.kind(of: error), privacy: .public)")
                await wait(backoff.next())
            }
        }
    }

    /// Returns when the server has answered for good: a request it calls invalid would be refused again.
    private func confirm(_ ids: [String]) async throws {
        do {
            try await tokens.authorized { [client, deviceId] token in
                try await client.confirm(ids, deviceId: deviceId, accessToken: token)
            }
        } catch let error as HTTPStatusError where error.status == 400 {
            Self.log.error(
                """
                Confirmation refused, dropped messageIds=\(ids.joined(separator: ","), privacy: .public) \
                \(Log.kind(of: error), privacy: .public)
                """)
        }
    }

    private func wait(_ duration: Duration) async {
        guard !isEnded else { return }
        let sleep = Task { [clock] in
            do {
                try await clock.sleep(for: duration)
            } catch {
                // Cancelled to cut the wait short: the caller looks at what changed.
            }
        }
        pause = sleep
        await sleep.value
        pause = nil
    }
}
