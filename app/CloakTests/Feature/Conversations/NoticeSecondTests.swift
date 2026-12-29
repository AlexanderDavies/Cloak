import Foundation
import GRDB
import Observation
import Testing
@testable import Cloak

/// A notice counts as told only after a whole second in the user's sight: then the server may delete its last copy of
/// the message.
@Suite(.timeLimit(.minutes(1))) @MainActor struct NoticeSecondTests {
    private static let one = "1 message couldn't be opened on this device and was skipped."
    private static let two = "2 messages couldn't be opened on this device and were skipped."
    private static let oneInTheChat = "A message couldn't be opened on this device and was skipped."
    private let test: MessagingScenario

    init() throws { test = try MessagingScenario() }

    @Test func notice_isToldAfterAWholeSecond() async throws {
        let list = test.openList()
        try test.receiveUnopenable("m1")
        #expect(list.unopenedNotice == Self.one)

        await test.pass(.milliseconds(900))
        #expect(try test.untoldIds() == ["m1"])
        #expect(try test.confirmations.pendingIds().isEmpty)

        await test.pass(.milliseconds(100))
        #expect(try test.untoldIds().isEmpty)
        #expect(try test.confirmations.pendingIds() == ["m1"])
    }

    /// A steady stream must not put off the first for ever.
    @Test func arrivalDuringTheSecond_needsItsOwn_withoutRestartingTheFirst() async throws {
        let list = test.openList()
        try test.receiveUnopenable("m1")
        await test.pass(.milliseconds(500))
        try test.receiveUnopenable("m2")
        #expect(list.unopenedNotice == Self.two)

        await test.pass(.milliseconds(500))
        #expect(try test.untoldIds() == ["m2"])
        #expect(try test.confirmations.pendingIds() == ["m1"])

        await test.pass(.milliseconds(500))
        #expect(try test.untoldIds().isEmpty)
    }

    // MARK: - Leaving

    @Test func listLeftDuringTheSecond_showsItAgainInTheChat() async throws {
        let list = test.openList()
        try test.receiveUnopenable("b1")
        await test.pass(.milliseconds(500))

        list.screenChanged(isInFront: false)
        list.screenLeft()
        await test.pass(.seconds(3))
        #expect(try test.untoldIds() == ["b1"])

        let chat = test.openChat()
        #expect(chat.unopenedNotice == Self.oneInTheChat)
        await test.pass(.milliseconds(900))
        #expect(try test.untoldIds() == ["b1"])
        await test.pass(.milliseconds(100))
        #expect(try test.untoldIds().isEmpty)
    }

    @Test func chatLeftDuringTheSecond_showsItAgainInTheList() async throws {
        let list = test.openList()
        list.screenChanged(isInFront: false)
        let chat = test.openChat()
        try test.receiveUnopenable("b1")
        await test.pass(.milliseconds(500))

        chat.screenChanged(isInFront: false)
        list.screenChanged(isInFront: true)
        #expect(list.unopenedNotice == Self.one)
        await test.pass(.milliseconds(900))
        #expect(try test.untoldIds() == ["b1"])
        await test.pass(.milliseconds(100))
        #expect(try test.untoldIds().isEmpty)
    }

    /// Between the tap and the screen's next frame, only the live check knows.
    @Test func coveredAtTheEndOfTheSecond_isNotTold_evenBeforeTheScreenHearsOfIt() async throws {
        let list = test.openList()
        try test.receiveUnopenable("m1")
        await test.pass(.milliseconds(500))
        test.isAppInFront = { false }

        await test.pass(.milliseconds(500))
        #expect(try test.untoldIds() == ["m1"])

        test.isAppInFront = { true }
        list.screenChanged(isInFront: false)
        list.screenChanged(isInFront: true)
        #expect(list.unopenedNotice == Self.one)
        await test.pass(.seconds(1))
        #expect(try test.untoldIds().isEmpty)
    }

    /// Locked and unlocked between two frames, or while the app was suspended, so that the screen never heard of it.
    @Test func coveredForAMomentDuringTheSecond_startsANewOne() async throws {
        let cover = Cover()
        test.isAppInFront = { !cover.isOn }
        let list = test.openList()
        try test.receiveUnopenable("m1")
        await test.pass(.milliseconds(600))

        cover.isOn = true
        cover.isOn = false
        await test.pass(.milliseconds(900))
        #expect(try test.untoldIds() == ["m1"])

        await test.pass(.milliseconds(100))
        #expect(try test.untoldIds().isEmpty)
        #expect(list.unopenedNotice == Self.one)
    }

    // MARK: - Out of sight

    @Test func noticeOutsideTheVisiblePart_isNotTold() async throws {
        let (list, chat) = (test.openList(), test.openChat())
        list.unopenedNoticeChanged(isVisible: false)
        chat.unopenedNoticeChanged(isVisible: false)
        try test.receiveUnopenable("b1")
        await test.pass(.seconds(3))
        #expect(try test.untoldIds() == ["b1"])

        list.unopenedNoticeChanged(isVisible: true)
        await test.pass(.milliseconds(500))
        list.unopenedNoticeChanged(isVisible: false)
        await test.pass(.milliseconds(500))
        #expect(try test.untoldIds() == ["b1"])

        chat.unopenedNoticeChanged(isVisible: true)
        await test.pass(.seconds(1))
        #expect(try test.untoldIds().isEmpty)
    }

    /// Layout can move a growing notice out of sight and back before a frame is drawn.
    @Test func outOfSightAndBackAtOnce_keepsTheSecond_butOtherwiseANewOneStarts() async throws {
        let list = test.openList()
        try test.receiveUnopenable("m1")
        await test.pass(.milliseconds(600))
        list.unopenedNoticeChanged(isVisible: false)
        list.unopenedNoticeChanged(isVisible: true)
        await test.pass(.milliseconds(400))
        #expect(try test.untoldIds().isEmpty)

        try test.receiveUnopenable("m2")
        await test.pass(.milliseconds(600))
        list.unopenedNoticeChanged(isVisible: false)
        await test.pass(.zero)
        list.unopenedNoticeChanged(isVisible: true)
        await test.pass(.milliseconds(900))
        #expect(try test.untoldIds() == ["m2"])
        await test.pass(.milliseconds(100))
        #expect(try test.untoldIds().isEmpty)
    }

    // MARK: - Endings

    @Test func signingOutDuringTheSecond_writesNothing() async throws {
        let list = test.openList()
        try test.expiry.note(OutgoingScenario.start, isBaseline: true)
        try test.receiveUnopenable("m1")
        #expect(list.showsExpiryNotice)
        await test.pass(.milliseconds(500))

        test.messaging.end()
        await test.pass(.seconds(3))

        #expect(try test.untoldIds() == ["m1"])
        #expect(try test.confirmations.pendingIds().isEmpty)
        #expect(try test.expiry.untold() == OutgoingScenario.start)
    }

    @Test func waiting_doesNotKeepTheScreensAlive() async throws {
        var list: ConversationListViewModel? = test.openList()
        var chat: ChatThreadViewModel? = test.openChat()
        try test.receiveUnopenable("b1")
        await test.pass(.milliseconds(500))
        weak let (oldList, oldChat) = (list, chat)
        #expect(oldList?.unopenedNotice != nil)
        #expect(oldChat?.unopenedNotice != nil)

        list = nil
        chat = nil

        #expect(oldList == nil)
        #expect(oldChat == nil)
        await test.pass(.seconds(1))
        #expect(try test.untoldIds() == ["b1"])
    }

    /// Another copy of it could be opened meanwhile, which removes its record.
    @Test func openedAfterAllDuringTheSecond_isNotMarked() async throws {
        let list = test.openList()
        try test.receiveUnopenable("m1", "m2")
        await test.pass(.milliseconds(500))
        try await test.database.write { try UnopenedRows.remove("m1", in: $0) }

        await test.pass(.milliseconds(500))

        #expect(try test.confirmations.pendingIds() == ["m2"])
        #expect(list.unopenedNotice == Self.two)
    }
}

@MainActor @Observable private final class Cover {
    var isOn = false
}
