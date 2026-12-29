import Foundation
import Testing
@testable import Cloak

@Suite struct ChatTimelineTests {
    /// Sunday 25 Oct 2026, 14:30 UTC.
    private static let now = Date(timeIntervalSince1970: 1_792_938_600)

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }

    private let formatter = MessageDateFormatter(calendar: Self.calendar, now: { Self.now })

    private func bubble(
        _ id: String, mine: Bool, state: OutgoingState = .sent, daysAgo: Int = 0, hour: Int = 9
    ) -> ChatBubble {
        // UTC has no DST, so whole-day and whole-hour offsets are exact.
        let sentAt = Self.calendar.startOfDay(for: Self.now)
            .addingTimeInterval(TimeInterval(-daysAgo * 86_400 + hour * 3_600))
        return ChatBubble(id: id, text: id, isMine: mine, sentAt: sentAt, state: mine ? state : nil)
    }

    private func headers(_ items: [ChatTimelineItem]) -> [String] {
        items.compactMap { if case .dayHeader(_, let label) = $0 { label } else { nil } }
    }

    private func messagesShowingStatus(_ items: [ChatTimelineItem]) -> [String] {
        items.compactMap {
            if case .message(let bubble, _, let showsStatus) = $0, showsStatus { bubble.id } else { nil }
        }
    }

    @Test func insertsADayHeaderBeforeTheFirstMessageOfEachDay() {
        let items = ChatTimeline.items(for: [
            bubble("a", mine: false, daysAgo: 1, hour: 9),
            bubble("b", mine: true, daysAgo: 1, hour: 10),
            bubble("c", mine: false, daysAgo: 0, hour: 9)
        ], keyChanges: [], formatter: formatter)

        #expect(headers(items) == ["Yesterday", "Today"])
        #expect(items.map(\.id).count == Set(items.map(\.id)).count)
        guard case .dayHeader = items[0], case .dayHeader = items[3] else {
            Issue.record("headers must precede the first message of each day")
            return
        }
    }

    @Test func carriesEachMessagesTimeLabel() {
        let items = ChatTimeline.items(for: [bubble("a", mine: false, hour: 14)], keyChanges: [], formatter: formatter)

        guard case .message(_, let time, _) = items.last else {
            Issue.record("expected a message item")
            return
        }
        #expect(time == "14:00")
    }

    /// The status follows the latest outgoing message even after the peer has replied, so the
    /// sender can always see whether their last message went out.
    @Test func showsSentOnlyOnTheLatestOutgoingMessage() {
        let items = ChatTimeline.items(for: [
            bubble("mine-1", mine: true, state: .sent, hour: 9),
            bubble("mine-2", mine: true, state: .sent, hour: 10),
            bubble("theirs", mine: false, hour: 11)
        ], keyChanges: [], formatter: formatter)

        #expect(messagesShowingStatus(items) == ["mine-2"])
    }

    /// Several can wait at once, and none of them may look sent.
    @Test func alwaysShowsTheStatusOfAWaitingMessage() {
        let items = ChatTimeline.items(for: [
            bubble("waiting-1", mine: true, state: .waiting, hour: 9),
            bubble("sent", mine: true, state: .sent, hour: 10),
            bubble("waiting-2", mine: true, state: .waiting, hour: 11)
        ], keyChanges: [], formatter: formatter)

        #expect(messagesShowingStatus(items) == ["waiting-1", "waiting-2"])
    }

    /// A failed message is never silently indistinguishable from a sent one, wherever it sits.
    @Test func alwaysShowsTheStatusOfAFailedMessage() {
        let items = ChatTimeline.items(for: [
            bubble("failed-early", mine: true, state: .notSent(canTryAgain: true), hour: 9),
            bubble("sent", mine: true, state: .sent, hour: 10),
            bubble("failed-latest", mine: true, state: .notSent(canTryAgain: true), hour: 11)
        ], keyChanges: [], formatter: formatter)

        #expect(messagesShowingStatus(items) == ["failed-early", "failed-latest"])
    }

    @Test func showsNoStatusOnIncomingMessages() {
        let items = ChatTimeline.items(for: [bubble("theirs", mine: false)], keyChanges: [], formatter: formatter)

        #expect(messagesShowingStatus(items).isEmpty)
    }

    @Test func emptyThreadHasNoItems() {
        #expect(ChatTimeline.items(for: [], keyChanges: [], formatter: formatter).isEmpty)
    }

    // MARK: - Key changes

    private func change(_ id: String, daysAgo: Int = 0, hour: Int) -> KeyChange {
        KeyChange(id: id, peerSub: "bob", noticedAt: bubble(id, mine: false, daysAgo: daysAgo, hour: hour).sentAt)
    }

    private func rows(_ items: [ChatTimelineItem]) -> [String] {
        items.map {
            switch $0 {
            case .dayHeader(_, let label): label
            case .keyChange(let id): id
            case .message(let bubble, _, _): bubble.id
            }
        }
    }

    @Test func keyChange_sitsAtItsTime_andBeforeAMessageOfTheSameTime() {
        let items = ChatTimeline.items(for: [
            bubble("a", mine: true, hour: 9),
            bubble("b", mine: true, state: .waiting, hour: 10),
            bubble("c", mine: false, hour: 11)
        ], keyChanges: [change("k1", hour: 10), change("k2", hour: 12)], formatter: formatter)

        #expect(rows(items) == ["Today", "a", "k1", "b", "c", "k2"])
        #expect(messagesShowingStatus(items) == ["b"])
    }

    @Test func dayWithOnlyAKeyChange_hasItsOwnHeader() {
        let items = ChatTimeline.items(
            for: [bubble("a", mine: false, daysAgo: 2), bubble("b", mine: false)],
            keyChanges: [change("k", daysAgo: 1, hour: 12)], formatter: formatter)

        #expect(rows(items) == ["Friday", "a", "Yesterday", "k", "Today", "b"])
        #expect(Set(items.map(\.id)).count == items.count)
    }

    @Test func keyChangeWithoutMessages_isShown() {
        let items = ChatTimeline.items(for: [], keyChanges: [change("k", hour: 12)], formatter: formatter)

        #expect(rows(items) == ["Today", "k"])
    }

    @Test func stateLabels_areTheExactCopy() {
        let states: [OutgoingState] = [
            .waiting, .sending, .sent, .notSent(canTryAgain: true), .notSent(canTryAgain: false)
        ]

        #expect(states.map { String(localized: $0.label) }
            == ["Waiting to send", "Sending…", "Sent", "Not sent", "Not sent"])
    }

    // MARK: - States

    @Test func severalStates_eachUnsentOneIsLabelled_andOnlyTheLatestSent() {
        let items = ChatTimeline.items(for: [
            bubble("not-sent", mine: true, state: .notSent(canTryAgain: true), hour: 9),
            bubble("sent-1", mine: true, hour: 10),
            bubble("waiting-1", mine: true, state: .waiting, hour: 11),
            bubble("waiting-2", mine: true, state: .waiting, hour: 12),
            bubble("sent-2", mine: true, hour: 13)
        ], keyChanges: [], formatter: formatter)

        #expect(messagesShowingStatus(items) == ["not-sent", "waiting-1", "waiting-2", "sent-2"])
    }

    /// Without its label it would look like a sent one, also with a message waiting behind it.
    @Test func messageBeingSent_isLabelled_whereverItIs() {
        let items = ChatTimeline.items(for: [
            bubble("sending", mine: true, state: .sending, hour: 9),
            bubble("waiting", mine: true, state: .waiting, hour: 10)
        ], keyChanges: [], formatter: formatter)

        #expect(messagesShowingStatus(items) == ["sending", "waiting"])
    }
}
