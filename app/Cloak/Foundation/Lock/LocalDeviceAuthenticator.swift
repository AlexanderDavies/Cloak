import Foundation
import LocalAuthentication
import OSLog

/// Face ID, Touch ID or the iPhone's passcode through LocalAuthentication. Only delegates to Apple's framework, so it
/// is verified by hand and excluded from coverage.
@MainActor
final class LocalDeviceAuthenticator: DeviceAuthenticator {
    private static let log = Log.logger(category: "lock")
    private static let policy = LAPolicy.deviceOwnerAuthentication

    /// The context of the latest prompt. A context works for one prompt and must outlive it.
    private var context: LAContext?

    var hasPasscode: Bool {
        var error: NSError?
        guard !LAContext().canEvaluatePolicy(Self.policy, error: &error), let error else { return true }
        return !(error.domain == LAError.errorDomain && error.code == LAError.Code.passcodeNotSet.rawValue)
    }

    func confirmOwner(reason: LocalizedStringResource) async -> Bool {
        context?.invalidate()
        let context = LAContext()
        self.context = context
        do {
            return try await context.evaluatePolicy(Self.policy, localizedReason: String(localized: reason))
        } catch {
            // A cancelled or failed prompt is an ordinary outcome: the app stays locked and offers Unlock.
            Self.log.notice("Owner not confirmed code=\((error as NSError).code, privacy: .public)")
            return false
        }
    }
}
