import Observation

/// Holds the running ``AppGraph``. It builds the first one when the first screen is built, because iOS can create the
/// `App` ahead of time, before the Keychain is readable; and a new one after each sign-out, so that nothing in memory
/// carries over to the next account.
@MainActor
@Observable
final class AppStartup {
    enum Outcome {
        case success(AppGraph)
        case failure(LaunchFailure)
    }

    /// Goes up when a sign-out has replaced ``outcome``. Screens that take it as their identity keep no state.
    private(set) var generation = 0

    @ObservationIgnored private var current: Outcome?
    @ObservationIgnored private let build: (_ onSignedOut: @escaping @MainActor () -> Void) -> Outcome

    /// - Parameter build: makes a graph on what is stored, without starting it. The graph calls `onSignedOut`, once,
    ///   when it has signed the user out.
    init(build: @escaping (_ onSignedOut: @escaping @MainActor () -> Void) -> Outcome) {
        self.build = build
    }

    /// The running graph, or why there is none. The first read builds and starts it, and announces no change, because
    /// SwiftUI reads this in `body`.
    var outcome: Outcome {
        // `current` is not observed, so whoever reads this has to follow the generation.
        _ = generation
        if let current { return current }
        let first = buildOutcome()
        current = first
        if case let .success(graph) = first { graph.start() }
        return first
    }

    private func buildOutcome() -> Outcome {
        // Weak, or the graph and this would keep each other alive.
        build { [weak self] in self?.startAfresh() }
    }

    /// One synchronous step, so the screen and the app switcher never show the old graph uncovered.
    private func startAfresh() {
        guard case let .success(old) = current else { return }
        let next = buildOutcome()
        switch next {
        case let .success(graph):
            old.sceneCover.handOver(to: graph.sceneCover)
            graph.start()
        case .failure:
            old.sceneCover.detach()
        }
        current = next
        generation += 1
    }
}
