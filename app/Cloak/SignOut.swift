import Foundation
import OSLog

/// Signs the user out of one ``AppGraph`` by deleting everything it stored. The database key goes first: that one step
/// makes the messages and keys unreadable, and until it succeeds nothing has changed. After it nothing stops the
/// sign-out, and the next launch deletes whatever is left.
@MainActor
final class SignOut {
    private static let log = Log.logger(category: "app")

    private let data: any LocalDataErasing
    private let session: SignInSession
    private let endMessaging: () -> Void
    /// Signing out happens once: later, the key and files in the same place belong to the next graph.
    private var hasBegun = false

    init(data: any LocalDataErasing, session: SignInSession, endMessaging: @escaping () -> Void) {
        self.data = data
        self.session = session
        self.endMessaging = endMessaging
    }

    /// Throws only when the key could not be deleted; the user is then still signed in and can try again.
    /// - Returns: whether this call signed the user out. `false` means that another one has, or still is.
    @discardableResult
    func run() async throws -> Bool {
        guard !hasBegun else { return false }
        try data.deleteKey()
        hasBegun = true
        // Not the task it returns, which waits for Keycloak.
        await session.signOut()
        // Before the database closes, so that nothing still running reaches for it.
        endMessaging()
        do {
            try data.deleteData()
        } catch {
            Self.log.error("Local data not deleted \(Log.kind(of: error), privacy: .public)")
        }
        return true
    }
}
