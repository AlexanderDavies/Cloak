import Foundation
import UIKit

/// Drives the sign-in screen (keel-ios:screens-and-design-system): runs ``AuthService/login(presenting:)`` once at a
/// time and turns its ``SignInError`` into the text the user sees. The tokens are returned to the caller, never
/// stored.
@MainActor @Observable
final class SignInViewModel {
    enum State: Equatable {
        case idle
        case signingIn
        case failed(LocalizedStringResource)
    }

    private static let log = Log.logger(category: "app")

    private(set) var state: State = .idle
    private let auth: AuthService

    init(auth: AuthService) {
        self.auth = auth
    }

    /// Returns the sign-in's tokens on success, else `nil`. A call while a sign-in is running returns `nil` at once.
    /// With no `presenter` (no window to present from) it fails with the generic text without calling `auth`.
    func signIn(presenting presenter: UIViewController?) async -> AuthTokens? {
        guard state != .signingIn else { return nil }
        guard let presenter else {
            Self.log.error("Sign-in failed no window to present from")
            state = .failed(Self.message(for: .failed))
            return nil
        }
        state = .signingIn
        do {
            let tokens = try await auth.login(presenting: presenter)
            state = .idle
            return tokens
        } catch {
            // `login` throws only `SignInError`; anything else is a slip and gets the generic text.
            let signInError = error as? SignInError ?? .failed
            let kind = Log.kind(of: error)
            if signInError == .cancelled {
                Self.log.info("Sign-in cancelled \(kind, privacy: .public)")
                state = .idle
            } else {
                Self.log.error("Sign-in failed \(kind, privacy: .public)")
                state = .failed(Self.message(for: signInError))
            }
            return nil
        }
    }

    private static func message(for error: SignInError) -> LocalizedStringResource {
        switch error {
        case .offline: "You're offline. Check your connection and try again."
        case .unavailable: "Cloak's sign-in service isn't available right now. Try again in a moment."
        case .cancelled, .failed: "Couldn't sign in. Try again."
        }
    }
}
