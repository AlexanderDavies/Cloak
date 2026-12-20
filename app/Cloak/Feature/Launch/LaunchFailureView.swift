import SwiftUI

/// The screen shown when the app cannot start: a fixed title and what to do, read as one accessibility element.
struct LaunchFailureView: View {
    let failure: LaunchFailure

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text(failure.title)
                .font(.headline)
            Text(failure.message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("launchFailure")
    }
}

#Preview("Configuration") {
    LaunchFailureView(failure: .configuration)
}

#Preview("Storage, large type, dark") {
    LaunchFailureView(failure: .storage)
        .environment(\.dynamicTypeSize, .accessibility3)
        .preferredColorScheme(.dark)
}
