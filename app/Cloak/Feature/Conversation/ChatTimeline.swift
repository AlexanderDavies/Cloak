import Foundation

/// One row of the chat thread: a centred day separator, a notice that the contact's keys changed, or a message with
/// its time and whether its send status is shown beneath it.
enum ChatTimelineItem: Identifiable, Equatable {
    case dayHeader(id: String, label: String)
    case keyChange(id: String)
    case message(ChatBubble, time: String, showsStatus: Bool)

    var id: String {
        switch self {
        case .dayHeader(let id, _), .keyChange(let id): id
        case .message(let bubble, _, _): bubble.id
        }
    }
}

/// Lays out an ordered thread and the contact's key changes into day-separated rows and decides which messages
/// show a status.
enum ChatTimeline {
    static let keyChangeNotice: LocalizedStringResource = """
        This person's security keys changed. \
        They may have a new iPhone, have reinstalled Cloak or have signed out and back in. \
        Messages they hadn't received won't arrive.
        """

    /// A message that is not sent always shows its state, so it can never pass for a sent one. "Sent" shows
    /// only on the latest outgoing message — even after the peer replies — so the sender can always
    /// tell whether their last message went out, without a label under every bubble.
    ///
    /// Both lists are ordered by time. A key change sits at the time it was noticed, before a message of that time.
    static func items(
        for bubbles: [ChatBubble], keyChanges: [KeyChange], formatter: MessageDateFormatter
    ) -> [ChatTimelineItem] {
        let latestOutgoingId = bubbles.last(where: \.isMine)?.id
        var items: [ChatTimelineItem] = []
        var currentDay: String?
        func startDay(of date: Date, before id: String) {
            let day = formatter.dayLabel(for: date)
            guard day != currentDay else { return }
            items.append(.dayHeader(id: "day-\(id)", label: day))
            currentDay = day
        }
        var upcomingChanges = keyChanges[...]
        func addKeyChanges(until date: Date) {
            while let change = upcomingChanges.first, change.noticedAt <= date {
                startDay(of: change.noticedAt, before: change.id)
                items.append(.keyChange(id: change.id))
                upcomingChanges.removeFirst()
            }
        }
        for bubble in bubbles {
            addKeyChanges(until: bubble.sentAt)
            startDay(of: bubble.sentAt, before: bubble.id)
            let showsStatus = bubble.state.map { $0 != .sent || bubble.id == latestOutgoingId } ?? false
            items.append(.message(bubble, time: formatter.timeLabel(for: bubble.sentAt), showsStatus: showsStatus))
        }
        addKeyChanges(until: .distantFuture)
        return items
    }
}

extension OutgoingState {
    var isNotSent: Bool {
        if case .notSent = self { true } else { false }
    }

    /// The words for each state — colour is never the only signal (design system).
    var label: LocalizedStringResource {
        switch self {
        case .waiting: "Waiting to send"
        case .sending: "Sending…"
        case .sent: "Sent"
        case .notSent: "Not sent"
        }
    }
}
