import Foundation
import OSLog

/// Drives the start-conversation screen: resolves a typed handle to a `ResolvedRecipient`.
///
/// State machine:
/// - `.idle` → user hasn't tapped "Find" yet
/// - `.lookingUp` → resolution in progress
/// - `.ready(ResolvedRecipient)` → resolved; view navigates to the chat thread
/// - `.notFound` → no user with that handle exists
/// - `.failed(String)` → the lookup failed; fixed text for why (offline, sign-in not confirmed,
///   server or sign-in service unavailable, anything else), never the error's own (keel-ios:api-and-errors)
///
/// keel-ios:screens-and-design-system: `@Observable` view model — all behaviour here; the view is a dumb pass-through.
/// keel-ios:concurrency: `@MainActor` for Swift 6 strict concurrency; `tokens` is `Sendable`.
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
    private let tokens: any AccessTokens

    init(lookup: UserLookupClient, tokens: any AccessTokens) {
        self.lookup = lookup
        self.tokens = tokens
    }

    /// Resolves `handle` to a `ResolvedRecipient`.
    ///
    /// Sets `.lookingUp` immediately, then either `.ready`, `.notFound`, or `.failed`.
    /// Surfaced-error discipline (keel-ios:api-and-errors): every error path updates `state`; none are swallowed.
    func resolve() async {
        state = .lookingUp
        do {
            let recipient = try await tokens.authorized { [lookup, handle] in
                try await lookup.lookup(handle: handle, accessToken: $0)
            }
            state = .ready(recipient)
        } catch UserLookupError.notFound {
            state = .notFound
        } catch {
            Self.log.error("User lookup failed \(Log.kind(of: error), privacy: .public)")
            state = .failed(Self.failureText(for: error))
        }
    }

    /// Clears a failure left by the ended sign-in. The handle, and an answer about it, stay.
    func signedInAgain() {
        if case .failed = state { state = .idle }
    }

    /// Fixed text for each lookup or renewal failure; never the error's own description
    /// (keel-ios:api-and-errors §14.2).
    private static func failureText(for error: any Error) -> String {
        switch error {
        case UserLookupError.offline, RenewalError.offline: "You're offline. Check your connection and try again."
        // Refused even with a renewed token, which can be the server's own trouble reaching Keycloak.
        case UserLookupError.unauthorized: "Cloak couldn't confirm your sign-in. Try again in a moment."
        case UserLookupError.unavailable, RenewalError.unavailable:
            "Cloak's server isn't available right now. Try again in a moment."
        default: "Couldn't look up that person. Try again."
        }
    }
}
