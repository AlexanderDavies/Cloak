import SwiftUI
import Testing
import UIKit
@testable import Cloak

/// The lines under the real conversation list and chat: they come, grow and go without disturbing the list or a notice.
@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor struct LinesUnderTheListTests {
    private let test: MessagingScenario

    init() throws { test = try MessagingScenario(backlog: GatedSync([.blocked])) }

    /// The second message makes the text wrap onto another line, which moves the notice for a moment.
    @Test func countWrappingOntoAnotherLine_doesNotRestartTheRunningSecond() async throws {
        let one = "1 message couldn't be opened on this device and was skipped."
        let font = UIFont.preferredFont(
            forTextStyle: .caption1, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large))
        let width = (one as NSString).size(withAttributes: [.font: font]).width + 32 + 4
        let window = try TestWindow(test.makeListView(), size: CGSize(width: width.rounded(.up), height: 700))
        defer { window.close() }
        try test.receiveUnopenable("b1")
        _ = try await window.text(showing: "1 message couldn't be opened")
        let lines = try #require(window.all(UIScrollView.self).last)
        let height = lines.bounds.height
        await test.pass(.milliseconds(500))

        try test.receiveUnopenable("b2")
        try await window.untilDrawn("the count on more lines") { lines.bounds.height > height + 5 }
        await test.pass(.milliseconds(500))
        #expect(try test.untoldIds() == ["b2"])
        #expect(try test.confirmations.pendingIds() == ["b1"])

        await test.pass(.milliseconds(500))
        #expect(try test.untoldIds().isEmpty)
    }

    /// 34 points of it lie in the safe area.
    @Test func noLines_theBottomOfTheListTakesTouches() async throws {
        for row in 1...40 { try test.save("row \(row)", at: Double(row), with: "contact \(row)") }
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        _ = try await window.text(showing: "row 40")
        let list = try await window.shown(UICollectionView.self)

        for height in [5, 17, 30, 60] {
            let touched = window.touched(above: CGFloat(height))
            #expect(touched?.isDescendant(of: list) == true, "\(height): \(String(describing: touched))")
        }
    }

    @Test func linesComingAndGoing_keepTheListWhereItWas() async throws {
        for row in 1...40 { try test.save("row \(row)", at: Double(row), with: "contact \(row)") }
        let window = try TestWindow(test.makeListView())
        defer { window.close() }
        _ = try await window.text(showing: "row 40")
        let list = try await window.shown(UICollectionView.self)
        list.setContentOffset(CGPoint(x: 0, y: list.contentOffset.y + 900), animated: false)
        _ = try await window.text(showing: "row 25")
        let place = list.contentOffset

        await test.fetch()
        _ = try await window.text(showing: "Couldn't save new messages")
        #expect(window.first(UICollectionView.self) === list)
        #expect(list.contentOffset == place)

        await test.fetch()
        try await window.untilDrawn("the list without the line") { !test.messaging.isSavingBlocked }
        try await window.untilDrawn("the bottom of the list") {
            window.touched(above: 17)?.isDescendant(of: list) == true
        }
        #expect(window.first(UICollectionView.self) === list)
        #expect(list.contentOffset == place)
    }

    // MARK: - The chat

    enum ChatLine: String, CaseIterable {
        case count = "A message couldn't be opened"
        case error = "Couldn't load this conversation"
        case connecting = "Connecting"
    }

    /// The lines are left out unless `hasLines` knows of the one there is.
    @Test(arguments: ChatLine.allCases) func eachLineOfTheChat_showsWithoutTheOthers(line: ChatLine) async throws {
        let test = try MessagingScenario([ScriptedTransport(holdsFirst: true)])
        try test.save("hello", at: 10)
        let chat = test.makeChat()
        let window = try TestWindow(ChatThreadView(model: chat))
        defer { window.close() }
        _ = try await window.text(showing: "hello")
        #expect(!chat.hasLines)

        switch line {
        case .count:
            try test.receiveUnopenable("b1")
        case .error:
            try await test.database.write { try $0.execute(sql: "ALTER TABLE message RENAME TO lost") }
            test.messaging.events.post(
                .synced(BacklogSyncResult(outcome: .completed, explainsEarlierMessages: false)))
        case .connecting:
            test.messaging.enterForeground()
            await test.clock.sleeps.wait(for: 1)
            test.clock.advance(by: .seconds(3))
            await test.wait { chat.showsConnecting }
        }

        #expect(chat.hasLines)
        _ = try await window.text(showing: line.rawValue)
        #expect((chat.unopenedNotice != nil) == (line == .count))
        #expect((chat.error != nil) == (line == .error))
        #expect(chat.showsConnecting == (line == .connecting))
    }
}
