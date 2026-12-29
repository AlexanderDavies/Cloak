import SwiftUI
import Testing
import UIKit
@testable import Cloak

/// The real conversation list: what its notices and rows say, and when it is in front.
@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor struct ConversationListScreenTests {
    private let test: MessagingScenario

    init() throws { test = try MessagingScenario(backlog: GatedSync([.blocked])) }

    // MARK: - Texts

    @Test func expiryAndSavingFailure_areSaidInFull() async throws {
        try test.expiry.note(OutgoingScenario.start, isBaseline: true)
        try test.save("hello", at: 10)
        let window = try TestWindow(test.makeListView())
        defer { window.close() }

        await test.fetch()

        _ = try await window.text(
            showing: "Some messages sent to you weren't delivered within 30 days and were deleted.", "hello",
            "Couldn't save new messages on this iPhone. Cloak will keep trying.")
    }

    @Test func expiry_showsAboveTheEmptyStateToo() async throws {
        try test.expiry.note(OutgoingScenario.start, isBaseline: true)
        let window = try TestWindow(test.makeListView())
        defer { window.close() }

        _ = try await window.text(showing: "weren't delivered within 30 days", "No conversations yet")
    }

    /// The asterisks are the user's, not formatting.
    @Test func unsentLatestMessage_saysNotSent_withTheMessage() async throws {
        let accessibility = try AccessibilitySwitch(turningOn: .automation)
        defer { accessibility.turnOff() }
        try test.save("a **lost** one", at: 10, with: "bob", isMine: true, status: .failed)
        try test.save("arrived", at: 20, with: "carol", isMine: true)
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        _ = try await window.text(showing: "arrived", "Not sent: a")

        let labels = window.accessibilityLabels()

        #expect(labels.contains { $0.contains("bob") && $0.contains("Not sent: a **lost** one") }, "\(labels)")
        #expect(labels.contains { $0.contains("carol") && $0.contains("arrived") }, "\(labels)")
        #expect(!labels.contains { $0.contains("carol") && $0.contains("Not sent") })
    }

    /// "Not sent" alone fills a line there.
    @Test func unsentLatestMessage_atTheLargestTextSize_stillShowsTheMessage() async throws {
        try test.save("tickets", at: 10, isMine: true, status: .failed)
        let window = try TestWindow(test.makeListView(), textSize: .accessibilityExtraExtraExtraLarge)
        defer { window.close() }

        _ = try await window.text(showing: "Not sent", "tickets")
    }

    // MARK: - In front

    /// A chat with somebody else says nothing of it, so nobody was told before the user is back on the list.
    @Test func chatOnTop_theListTellsOnlyAfterGoingBack() async throws {
        try test.save("hello", at: 10, with: "bob")
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        try await window.openFirstConversation()
        await test.repository.waitUntilAChatReads("hello")
        try await window.untilTransitionEnds(screens: 2)

        try test.receiveUnopenable("c1", from: "carol")
        try await window.untilTransitionEnds(screens: 2)
        #expect(try test.untoldIds() == ["c1"])

        try test.receiveUnopenable("b1", from: "bob")
        _ = try await window.text(showing: "A message couldn't be opened")
        try await window.passSeconds(2, of: test)
        #expect(try test.untoldIds() == ["c1"])

        try await window.goBack()
        _ = try await window.text(showing: "1 message couldn't be opened")
        try await window.passSeconds(2, of: test)
        #expect(try test.untoldIds().isEmpty)
    }

    /// The path has changed, but the list hears of it only with the next frame.
    @Test func chatOpenedStraightAfterArrival_leavesTheMessageUntold_andTheListTellsLater() async throws {
        try test.save("hello", at: 10, with: "bob")
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        _ = try await window.text(showing: "hello")

        try test.receiveUnopenable("c1", from: "carol")
        _ = try await window.text(showing: "1 message couldn't be opened")
        try await window.openFirstConversation()
        await test.pass(.seconds(1))
        try test.receiveUnopenable("c2", from: "carol")
        #expect(try test.untoldIds() == ["c1", "c2"])
        try await window.passSeconds(3, of: test)
        #expect(try test.untoldIds() == ["c1", "c2"])
        #expect(try test.confirmations.pendingIds().isEmpty)

        try await window.untilTransitionEnds(screens: 2)
        try await window.goBack()
        _ = try await window.text(showing: "2 messages couldn't be opened")
        try await window.passSeconds(2, of: test)
        #expect(try test.untoldIds().isEmpty)
    }

    @Test func chatLeftStraightAfterArrival_leavesTheMessageToTheList() async throws {
        try test.save("hello", at: 10, with: "bob")
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        try await window.openFirstConversation()
        await test.repository.waitUntilAChatReads("hello")
        try await window.untilTransitionEnds(screens: 2)

        try test.receiveUnopenable("b1", from: "bob")
        _ = try await window.text(showing: "A message couldn't be opened")
        try await window.goBack()
        await test.pass(.milliseconds(900))
        #expect(try test.untoldIds() == ["b1"])

        _ = try await window.text(showing: "1 message couldn't be opened")
        try await window.passSeconds(2, of: test)
        #expect(try test.untoldIds().isEmpty)
    }

    /// The chat still moves off the screen, but whatever comes now is the list's to tell.
    @Test func chatBeingLeft_tellsNothingMore() async throws {
        try test.save("hello", at: 10, with: "bob")
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        try await window.openFirstConversation()
        await test.repository.waitUntilAChatReads("hello")
        try await window.untilTransitionEnds(screens: 2)

        try await window.goBack()
        try await window.untilDrawn("the chat on its way out") { window.isInTransition }
        try test.receiveUnopenable("b1", from: "bob")
        #expect(window.isInTransition)

        _ = try await window.text(showing: "1 message couldn't be opened")
    }

    /// The app is covered, and uncovered again, without any other change of the screen.
    @Test func coveredApp_tellsOnceUncovered() async throws {
        let app = Covering()
        test.isAppInFront = { !app.isCovered }
        try test.save("hello", at: 10)
        app.isCovered = true
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        _ = try await window.text(showing: "hello")
        try test.receiveUnopenable("b1")
        try await window.untilTransitionEnds(screens: 1)
        #expect(try test.untoldIds() == ["b1"])

        app.isCovered = false

        _ = try await window.text(showing: "1 message couldn't be opened")
        try await window.passSeconds(2, of: test)
        #expect(try test.untoldIds().isEmpty)
    }

    // MARK: - In sight

    @Test(arguments: [0, 1]) func expiryInSight_isTold(conversations: Int) async throws {
        for row in 0..<conversations { try test.save("row \(row)", at: Double(row)) }
        try test.expiry.note(OutgoingScenario.start, isBaseline: true)
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        _ = try await window.text(showing: "weren't delivered within 30 days")

        try await window.passSeconds(2, of: test)

        #expect(try test.expiry.untold() == nil)
    }

    /// It comes while the user reads further down, and goes to the top.
    @Test func expiryAboveTheVisiblePart_isToldOnlyOnceScrolledTo() async throws {
        for row in 1...40 { try test.save("row \(row)", at: Double(row), with: "contact \(row)") }
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        _ = try await window.text(showing: "row 40")
        let list = try await window.shown(UICollectionView.self)
        let top = list.contentOffset
        list.setContentOffset(CGPoint(x: 0, y: top.y + 900), animated: false)
        _ = try await window.text(showing: "row 25")

        try test.expiry.note(OutgoingScenario.start, isBaseline: true)
        await test.fetch()
        try await window.passSeconds(3, of: test)
        #expect(try test.expiry.untold() == OutgoingScenario.start)

        // Not used up by opening a chat either.
        list.delegate?.collectionView?(list, didSelectItemAt: try #require(list.indexPathsForVisibleItems.first))
        try await window.untilTransitionEnds(screens: 2)
        try await window.passSeconds(2, of: test)
        try await window.goBack()
        try await window.untilTransitionEnds(screens: 1)
        try await window.passSeconds(2, of: test)
        #expect(try test.expiry.untold() == OutgoingScenario.start)

        list.setContentOffset(CGPoint(x: 0, y: -2000), animated: false)
        list.setContentOffset(CGPoint(x: 0, y: -list.adjustedContentInset.top), animated: false)
        _ = try await window.text(showing: "weren't delivered within 30 days")
        try await window.passSeconds(2, of: test)
        #expect(try test.expiry.untold() == nil)

        // Told, it still stays until the user leaves.
        _ = try await window.text(showing: "weren't delivered within 30 days")
    }

    /// Its row is still there, under the navigation bar.
    @Test func expiryScrolledUnderTheBar_isNotTold() async throws {
        for row in 1...40 { try test.save("row \(row)", at: Double(row), with: "contact \(row)") }
        try test.expiry.note(OutgoingScenario.start, isBaseline: true)
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        _ = try await window.text(showing: "weren't delivered within 30 days")
        let list = try await window.shown(UICollectionView.self)
        let top = list.contentOffset

        list.setContentOffset(CGPoint(x: 0, y: top.y + 150), animated: false)
        try await window.passSeconds(3, of: test)
        #expect(list.indexPathsForVisibleItems.contains([0, 0]))
        #expect(try test.expiry.untold() == OutgoingScenario.start)

        list.setContentOffset(top, animated: false)
        try await window.passSeconds(2, of: test)
        #expect(try test.expiry.untold() == nil)
    }

    /// Everything at once does not fit. The count comes first and the rest scrolls, with the list still above it.
    @Test func everyLine_atTheLargestTextSize_showsTheCountFirst_andLeavesTheList() async throws {
        try test.save("tickets", at: 10)
        let window = try TestWindow(
            test.makeListView(), textSize: .accessibilityExtraExtraExtraLarge)
        defer { window.close() }
        await test.fetch()
        try test.receiveUnopenable("b1", "b2")
        try await test.database.write { try $0.execute(sql: "ALTER TABLE message RENAME TO lost") }
        test.messaging.events.post(.synced(BacklogSyncResult(outcome: .blocked, explainsEarlierMessages: false)))

        _ = try await window.text(showing: "2 messages", "were skipped")
        try await window.passSeconds(2, of: test)

        #expect(try test.untoldIds().isEmpty)
        let list = try await window.shown(UICollectionView.self)
        #expect(list.bounds.height > 250)
    }

    /// On a small screen even the count can be too tall, and is told only once its end was scrolled to.
    @Test func countCutOff_isNotToldBeforeItsEndIsInSight() async throws {
        let window = try TestWindow(
            test.makeListView(), textSize: .accessibilityExtraExtraExtraLarge, size: CGSize(width: 320, height: 400))
        defer { window.close() }
        try test.receiveUnopenable("b1", "b2")
        _ = try await window.text(showing: "2 mes")
        try await window.passSeconds(3, of: test)
        #expect(try test.untoldIds() == ["b1", "b2"])

        let lines = try #require(window.all(UIScrollView.self).last)
        #expect(lines.contentSize.height > lines.bounds.height)
        lines.setContentOffset(
            CGPoint(x: 0, y: lines.contentSize.height - lines.bounds.height), animated: false)
        try await window.passSeconds(2, of: test)
        #expect(try test.untoldIds().isEmpty)
    }

    // MARK: - VoiceOver

    @Test func count_isAnnouncedWhenItAppearsAndRises_onceEach() async throws {
        let app = Covering()
        test.isAppInFront = { !app.isCovered }
        var announced: [String] = []
        try test.save("hello", at: 10)
        let window = try TestWindow(test.makeListView { announced.append($0) })
        defer { window.close() }
        _ = try await window.text(showing: "hello")

        try test.receiveUnopenable("b1")
        _ = try await window.text(showing: "1 message couldn't be opened")
        let one = "1 message couldn't be opened on this device and was skipped."
        #expect(announced == [one])

        // Covered, it says nothing, and what was said is not repeated.
        app.isCovered = true
        try test.receiveUnopenable("b2")
        try await window.passSeconds(1, of: test)
        #expect(announced == [one])
        app.isCovered = false
        _ = try await window.text(showing: "2 messages couldn't be opened")
        let two = "2 messages couldn't be opened on this device and were skipped."
        #expect(announced == [one, two])
        for isCovered in [true, false] {
            app.isCovered = isCovered
            try await window.passSeconds(1, of: test)
        }
        #expect(announced == [one, two])
    }

    @Test func countInTheChat_isAnnounced() async throws {
        var announced: [String] = []
        try test.save("hello", at: 10)
        let window = try TestWindow(ChatThreadView(model: test.makeChat()) { announced.append($0) })
        defer { window.close() }
        _ = try await window.text(showing: "hello")

        try test.receiveUnopenable("b1")

        _ = try await window.text(showing: "A message couldn't be opened")
        #expect(announced == ["A message couldn't be opened on this device and was skipped."])
    }
}

private extension TestWindow {
    /// Moves the test's time on second by second, with the screen drawn before and after each.
    func passSeconds(_ count: Int, of test: MessagingScenario) async throws {
        try await untilDrawn("a frame") { true }
        for _ in 1...count {
            await test.pass(.seconds(1))
            try await untilDrawn("a frame") { true }
        }
    }
}

@MainActor @Observable private final class Covering {
    var isCovered = false
}
