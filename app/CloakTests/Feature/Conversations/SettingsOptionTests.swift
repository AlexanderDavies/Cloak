import SwiftUI
import Testing
@testable import Cloak

@Suite struct SettingsOptionTests {
    /// The menu lists every case in this order, and shows a destructive one in red.
    @Test("spec:sign-in-session/sign-out-is-the-last-menu-option")
    func signOut_isLast_andDestructive() throws {
        let last = try #require(SettingsOption.allCases.last)

        #expect(last == .signOut)
        #expect(last.role == .destructive)
        #expect(String(localized: last.title) == "Sign Out")
    }
}
