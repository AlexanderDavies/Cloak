import Foundation
import Testing
@testable import Cloak

/// Answers owner prompts at once with `answer`, or holds each one open while `answer` is `nil` until
/// ``finish(prompt:confirmed:)``.
@MainActor
final class FakeDeviceAuthenticator: DeviceAuthenticator {
    var hasPasscode = true
    var answer: Bool?
    /// The reason shown by each prompt, in order.
    private(set) var reasons: [String] = []
    private var held: [Int: CheckedContinuation<Bool, Never>] = [:]

    init(answer: Bool? = true) {
        self.answer = answer
    }

    var prompts: Int { reasons.count }

    func confirmOwner(reason: LocalizedStringResource) async -> Bool {
        reasons.append(String(localized: reason))
        if let answer { return answer }
        let prompt = prompts
        // Ends with the test, so a prompt nobody finishes fails on the time limit instead of hanging the suite.
        return await withTaskCancellationHandler {
            await withCheckedContinuation { held[prompt] = $0 }
        } onCancel: {
            Task { @MainActor in self.finish(prompt: prompt, confirmed: false) }
        }
    }

    /// Returns once `count` prompts have been shown. The lock runs on the main actor too, so giving way to it is
    /// enough; a prompt that never comes fails here at once.
    func waitForPrompts(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async {
        for _ in 0..<1000 where prompts < count { await Task.yield() }
        #expect(prompts >= count, "The prompt was never shown", sourceLocation: sourceLocation)
    }

    /// Ends a held prompt, numbered from 1.
    func finish(prompt: Int, confirmed: Bool) {
        held.removeValue(forKey: prompt)?.resume(returning: confirmed)
    }
}
