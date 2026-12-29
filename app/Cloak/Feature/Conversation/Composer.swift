import Foundation
import Observation

/// The text being written, and whether it can be sent: it must not be blank, and must fit in one message.
@MainActor
@Observable
final class Composer {
    private static let tooLong: LocalizedStringResource = "This message is too long. Shorten it to send."

    var draft = "" { didSet { judge() } }
    private(set) var canSend = false
    /// Why a text that is not blank cannot be sent.
    private(set) var notice: LocalizedStringResource?
    @ObservationIgnored private var isNoticeAnnounced = false

    /// The draft without the space around it.
    private var text: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Hands the text to `save` if it can be sent, and empties the field once it is saved.
    func send(_ save: (String) -> Bool) {
        guard canSend, save(text) else { return }
        draft = ""
    }

    /// The notice, if VoiceOver has not said it since it appeared.
    func takeAnnouncement() -> String? {
        guard let notice, !isNoticeAnnounced else { return nil }
        isNoticeAnnounced = true
        return String(localized: notice)
    }

    private func judge() {
        let text = text
        // Only the size counts, which does not depend on the moment.
        let isTooLong = MessageContent(sentAt: Date(), text: text).isTooLong
        canSend = !text.isEmpty && !isTooLong
        notice = isTooLong ? Self.tooLong : nil
        if !isTooLong { isNoticeAnnounced = false }
    }
}
