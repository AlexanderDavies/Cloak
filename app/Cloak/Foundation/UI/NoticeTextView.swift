import SwiftUI

/// A centred line that tells the user something that is not an error, among a screen's content. VoiceOver reads it as
/// text. It wraps rather than being cut off, so put it inside what scrolls.
/// Shared UI (Foundation level), so any feature can show it without depending on another.
struct NoticeTextView: View {
    let text: Text

    var body: some View {
        text
            .font(.footnote)
            .foregroundStyle(Color(.textSecondary))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity)
    }
}

#Preview("Short") {
    NoticeTextView(text: Text(verbatim: "Something changed."))
}

#Preview("Long, large type, dark") {
    ScrollView { NoticeTextView(text: Text(verbatim: String(repeating: "Something changed. ", count: 6))) }
        .environment(\.dynamicTypeSize, .accessibility3)
        .preferredColorScheme(.dark)
}
