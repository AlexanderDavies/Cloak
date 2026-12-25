import SwiftUI
import Testing
import UIKit
@testable import Cloak

/// The chat follows its last row, also one added while the scroll to the row before is still moving.
@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor struct ChatScrollTests {
    enum Row { case message, keyChange }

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
}

/// A chat longer than the screen, open in a window.
@MainActor
private struct OpenChat {
    let window: TestWindow
    private let rows: StoredRows
    private let model: ChatThreadViewModel

    init() throws {
        rows = try StoredRows()
        for _ in 1...40 { try rows.add(.message) }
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
            try repository.save(StoredMessage(
                messageId: "message-\(count)", conversationId: ConversationKey.of(["alice", "bob"]), peerSub: "bob",
                isMine: true, sentAt: time, body: "hello", status: .sent))
        case .keyChange:
            keyChanges.append(KeyChange(id: "change-\(count)", peerSub: "bob", noticedAt: time))
        }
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
