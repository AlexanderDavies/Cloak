import Foundation

/// Ends the test run when the main thread stops answering. A test cannot fail while it waits for a hung main thread,
/// and its time limit cannot stop it.
struct HangWatcher: Sendable {
    private let stopped = DispatchSemaphore(value: 0)

    init(limit: TimeInterval = 30) {
        let stopped = stopped
        Thread.detachNewThread {
            while stopped.wait(timeout: .now() + 0.5) == .timedOut {
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                guard answered.wait(timeout: .now() + limit) == .success else {
                    fatalError("The main thread has not answered for \(limit) seconds")
                }
            }
        }
    }

    func stop() { stopped.signal() }
}
