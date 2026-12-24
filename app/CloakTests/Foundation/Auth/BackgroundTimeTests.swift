import Testing
import UIKit
@testable import Cloak

@Suite struct UIKitBackgroundTimeTests {
    @Test @MainActor func work_returnsItsValue_orThrowsItsError() async throws {
        let background = UIKitBackgroundTime(application: .shared)

        #expect(try await background.run { "done" } == "done")
        await #expect(throws: RenewalError.offline) {
            try await background.run { throw RenewalError.offline }
        }
    }
}
