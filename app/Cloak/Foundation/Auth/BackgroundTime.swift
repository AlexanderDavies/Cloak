import UIKit

/// Asks iOS for time to finish work, such as a renewal or a message being sent, when the app is left part-way.
protocol BackgroundTime: Sendable {
    /// Runs `work` to its end, returning its value or throwing its error and no other.
    func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T
}

/// Holds a UIKit background task while the work runs. When iOS's time runs out the task is given back, or iOS would
/// kill the app; the work is not cancelled and carries on when the app next runs.
struct UIKitBackgroundTime: BackgroundTime {
    private let application: UIApplication

    init(application: UIApplication) {
        self.application = application
    }

    func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        let time = await BackgroundTask(application)
        do {
            let value = try await work()
            await time.end()
            return value
        } catch {
            await time.end()
            throw error
        }
    }
}

/// One UIKit background task, ended exactly once: by the work finishing or by iOS's time running out.
@MainActor
private final class BackgroundTask {
    private let application: UIApplication
    private var identifier = UIBackgroundTaskIdentifier.invalid

    init(_ application: UIApplication) {
        self.application = application
        identifier = application.beginBackgroundTask { [weak self] in self?.end() }
    }

    func end() {
        guard identifier != .invalid else { return }
        application.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
