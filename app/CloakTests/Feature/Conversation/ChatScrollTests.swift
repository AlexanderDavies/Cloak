import SwiftUI
import Testing
import UIKit
@testable import Cloak

/// The chat follows its last row, also one added while the scroll to the row before is still moving.
@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor struct ChatScrollTests {
    enum Row { case message, longMessage, keyChange }

    fileprivate static let longText = String(repeating: "the quick brown fox jumps over the lazy dog ", count: 114)

    /// SwiftUI drops most of the scrolls asked for during another, not all, so one round could pass by luck.
    private static let rounds = 6

    @Test(arguments: [
        [Row.message, .keyChange],
        [.keyChange, .message],
        [.message, .message, .message, .keyChange]
    ])
    func rowsAddedWhileScrolling_theLastComesIntoView(_ rows: [Row]) async throws {
        let chat = try OpenChat()
        defer { chat.window.close() }
        let list = try await chat.window.shown(UIScrollView.self)
        try await chat.window.untilDrawn("the opened chat at its end") { list.isLong && list.isAtEnd }

        for round in 1...Self.rounds {
            for (index, row) in rows.enumerated() {
                let (height, offset) = (list.contentSize.height, list.contentOffset.y)
                try chat.add(row)
                guard index < rows.count - 1 else {
                    try await chat.window.untilDrawn("round \(round): the last row") {
                        list.contentSize.height > height && list.isAtEnd
                    }
                    break
                }
                try await chat.window.untilDrawn("round \(round): scrolling to row \(index + 1)") {
                    list.contentSize.height > height && list.contentOffset.y > offset
                }
            }
        }
    }

    /// With VoiceOver or another accessibility feature on, a lazy stack never ended the animated scroll past a row
    /// taller than the screen, and the app hung.
    @Test func accessibilityOn_messageAfterOneTallerThanScreen_comesIntoView() async throws {
        let accessibility = try AccessibilitySwitch(turningOn: .application)
        defer { accessibility.turnOff() }
        let watcher = HangWatcher { accessibility.turnOff() }
        defer { watcher.stop() }

        try await expectNewMessageInView(after: Array(repeating: .message, count: 5) + [.longMessage]) { window in
            // Without its accessibility elements the list did not hang.
            #expect(window.accessibilityLabels().contains { $0.hasPrefix(Self.longText) })
        }
    }

    /// A lazy stack guesses the height of the rows it has not drawn, and one long message puts the guess far off.
    @Test func longChatWithMessageTallerThanScreen_newMessage_comesIntoView() async throws {
        try await expectNewMessageInView(after: Array(repeating: .message, count: 40) + [.longMessage])
    }

    private func expectNewMessageInView(
        after rows: [Row], beforeIt check: (TestWindow) -> Void = { _ in }
    ) async throws {
        let chat = try OpenChat(rows)
        defer { chat.window.close() }
        let list = try await chat.window.shown(UIScrollView.self)
        try await chat.window.untilDrawn("the opened chat at its end") { list.isLong && list.isAtEnd }
        check(chat.window)
        let height = list.contentSize.height

        try chat.add(.message)

        try await chat.window.untilDrawn("the new message") { list.contentSize.height > height && list.isAtEnd }
    }
}

/// A chat longer than the screen, open in a window.
@MainActor
private struct OpenChat {
    let window: TestWindow
    private let rows: StoredRows
    private let model: ChatThreadViewModel

    init(_ stored: [ChatScrollTests.Row] = Array(repeating: .message, count: 40)) throws {
        rows = try StoredRows()
        for row in stored { try rows.add(row) }
        model = ChatThreadViewModel(
            recipient: ResolvedRecipient(sub: "bob", deviceId: 1), myDeviceId: 1, repository: rows.repository,
            mySub: "alice", bundleClient: UnreachableBundleClient(), establisher: FixedSessions(exists: true),
            crypto: ReadableCrypto(), keyChangeLog: rows, transport: ScriptedTransport(), tokens: FakeAccessTokens())
        window = try TestWindow(ChatThreadView(model: model, signedInAgain: 0, syncCount: 0))
    }

    func add(_ row: ChatScrollTests.Row) throws {
        try rows.add(row)
        model.loadHistory()
    }
}

/// Stores each row a second after the one before. Only the chat's view model reads the key changes, on the main actor.
@MainActor
private final class StoredRows: KeyChangeReading {
    let repository: WatchedRepository
    private var keyChanges: [KeyChange] = []
    private var count = 0

    init() throws { repository = try WatchedRepository() }

    func add(_ row: ChatScrollTests.Row) throws {
        count += 1
        let time = Date(timeIntervalSince1970: Double(count))
        switch row {
        case .message:
            try save("hello", at: time)
        case .longMessage:
            try save(ChatScrollTests.longText, at: time)
        case .keyChange:
            keyChanges.append(KeyChange(id: "change-\(count)", peerSub: "bob", noticedAt: time))
        }
    }

    private func save(_ body: String, at time: Date) throws {
        try repository.save(StoredMessage(
            messageId: "message-\(count)", conversationId: ConversationKey.of(["alice", "bob"]), peerSub: "bob",
            isMine: true, sentAt: time, body: body, status: .sent))
    }

    nonisolated func changes(peerSub: String) throws -> [KeyChange] { MainActor.assumeIsolated { keyChanges } }
}

private extension UIScrollView {
    var isLong: Bool { contentSize.height > bounds.height }

    /// Less than a row is below the visible part: only the list's padding.
    var isAtEnd: Bool {
        contentSize.height - (contentOffset.y + bounds.height - adjustedContentInset.bottom) < 20
    }
}
