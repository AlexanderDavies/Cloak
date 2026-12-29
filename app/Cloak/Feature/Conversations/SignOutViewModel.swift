import Foundation
import Observation
import OSLog

/// Asks before signing out, and says so when it failed. After a success the conversation list is gone, so nothing
/// happens here then.
@MainActor @Observable
final class SignOutViewModel {
    private static let log = Log.logger(category: "app")

    static let confirmationTitle: LocalizedStringResource = "Sign out of Cloak?"
    static let confirmationMessage: LocalizedStringResource = """
        Your messages will be deleted from this iPhone and can't be recovered. Messages sent to you while you're \
        signed out can't be read later.
        """
    static let failureTitle: LocalizedStringResource = "Couldn't sign out"
    static let failureMessage: LocalizedStringResource = "Your messages are still on this iPhone. Try again."

    /// Whether the alert that asks first is showing.
    var isConfirming = false
    /// Whether the alert about a failed sign-out is showing.
    var hasFailed = false

    /// Whether nothing of this covers the list and no sign-out is under way or done.
    var isIdle: Bool { !isConfirming && !hasFailed && !hasBegun }

    private let signOut: () async throws -> Void
    /// Stays set after a success: signing out happens once.
    private var hasBegun = false

    /// - Parameter signOut: throws only when nothing was deleted and the user is still signed in.
    init(signOut: @escaping () async throws -> Void) {
        self.signOut = signOut
    }

    func confirm() async {
        guard !hasBegun else { return }
        hasBegun = true
        do {
            try await signOut()
        } catch {
            Self.log.error("Sign-out failed \(Log.kind(of: error), privacy: .public)")
            hasBegun = false
            hasFailed = true
        }
    }
}
