import SwiftUI

/// A full-screen error state: a warning glyph, a fixed title and what to do, read as one accessibility element.
/// Shared UI (Foundation level), so the App layer and any feature can show it without depending on each other.
struct ErrorStateView: View {
    let title: LocalizedStringResource
    let message: LocalizedStringResource

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("errorState")
    }
}

#Preview("Short") {
    ErrorStateView(title: "Something went wrong", message: "Please restart the app.")
}

#Preview("Long, large type, dark") {
    ErrorStateView(
        title: "Local storage unavailable",
        message: "Cloak couldn't open its local encrypted database. Please restart the app.")
        .environment(\.dynamicTypeSize, .accessibility3)
        .preferredColorScheme(.dark)
}
