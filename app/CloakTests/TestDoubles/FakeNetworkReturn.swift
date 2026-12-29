@testable import Cloak

/// The network comes back when the test says so.
@MainActor
final class FakeNetworkReturn: NetworkReturn {
    /// Each time a listener asks for the next return, so the one before it has been handled.
    let reads = EventCount()
    let listeningEnded = EventCount()
    private let stream: AsyncStream<Void>.Continuation
    private let returned: AsyncStream<Void>

    init() { (returned, stream) = AsyncStream.makeStream() }

    nonisolated func returns() -> AsyncStream<Void> {
        AsyncStream(unfolding: { @MainActor [reads, listeningEnded, returned] in
            reads.record()
            for await _ in returned { return () }
            listeningEnded.record()
            return nil
        })
    }

    func comeBack() { stream.yield() }
}
