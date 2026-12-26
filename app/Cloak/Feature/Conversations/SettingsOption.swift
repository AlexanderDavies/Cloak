import SwiftUI

/// The options of the conversation list's settings menu, from top to bottom. Sign Out stays last.
enum SettingsOption: CaseIterable, Identifiable {
    case signOut

    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .signOut: "Sign Out"
        }
    }

    /// The system shows a destructive option in red.
    var role: ButtonRole? {
        switch self {
        case .signOut: .destructive
        }
    }
}
