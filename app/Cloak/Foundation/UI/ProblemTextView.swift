import SwiftUI

/// A short, centred red line, under a screen's content, about something that went wrong. It wraps rather than being
/// cut off.
/// Shared UI (Foundation level), so any feature can show it without depending on another.
struct ProblemTextView: View {
    let text: Text

    var body: some View {
        text
            .font(.caption)
            .foregroundStyle(Color(.textDanger))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal)
            .padding(.vertical, 4)
    }
}

#Preview("Light") {
    ProblemTextView(text: Text(verbatim: "Something went wrong."))
}

#Preview("Large type, dark") {
    ProblemTextView(text: Text(verbatim: "Something went wrong."))
        .environment(\.dynamicTypeSize, .accessibility5)
        .preferredColorScheme(.dark)
}
