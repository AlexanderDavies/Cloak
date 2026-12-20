import Foundation
import OSLog

/// Drives the start-conversation screen: resolves a typed handle to a `ResolvedRecipient`.
///
/// State machine:
/// - `.idle` → user hasn't tapped "Find" yet
/// - `.lookingUp` → resolution in progress
/// - `.ready(ResolvedRecipient)` → resolved; view navigates to the chat thread
/// - `.notFound` → no user with that handle exists
/// - `.failed(String)` → unexpected error; fixed text for the user, never the error's own (keel-ios:api-and-errors)
///
/// keel-ios:screens-and-design-system: `@Observable` view model — all behaviour here; the view is a dumb pass-through.
/// keel-ios:concurrency: `@MainActor` for Swift 6 strict concurrency; `tokenProvider` is `@Sendable`.
@MainActor @Observable
final class StartConversationViewModel {
    private static let log = Log.logger(category: "lookup")

    enum State: Equatable {
        case idle
        case lookingUp
        case ready(ResolvedRecipient)
        case notFound
        case failed(String)
    }

    private(set) var state: State = .idle
    var handle: String = ""

    private let lookup: UserLookupClient
    private let tokenProvider: @Sendable () async throws -> String

    init(lookup: UserLookupClient, tokenProvider: @escaping @Sendable () async throws -> String) {
        self.lookup = lookup
        self.tokenProvider = tokenProvider
    }

    /// Resolves `handle` to a `ResolvedRecipient`.
    ///
    /// Sets `.lookingUp` immediately, then either `.ready`, `.notFound`, or `.failed`.
    /// Surfaced-error discipline (keel-ios:api-and-errors): every error path updates `state`; none are swallowed.
    func resolve() async {
        state = .lookingUp
        do {
            let token = try await tokenProvider()
            let recipient = try await lookup.lookup(handle: handle, accessToken: token)
            state = .ready(recipient)
        } catch UserLookupError.notFound {
            state = .notFound
        } catch {
            Self.log.error("User lookup failed \(Log.kind(of: error), privacy: .public)")
            state = .failed("Couldn't look up that person. Check your connection and try again.")
        }
    }
}
