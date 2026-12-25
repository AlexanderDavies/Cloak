import SwiftUI
import Testing
import UIKit
@testable import Cloak

/// The texts about changed keys and earlier messages on the real screens, read from their pixels.
@Suite(.timeLimit(.minutes(1))) @MainActor struct NoticeScreenTests {
    private static let earlierMessages = "Messages from before you signed in"

    @Test func keyChange_showsTheNoticeInTheChat() async throws {
        let repository = try repositoryWithAMessage()
        let model = ChatThreadViewModel(
            recipient: ResolvedRecipient(sub: "bob", deviceId: 1), myDeviceId: 1, repository: repository,
            mySub: "alice", bundleClient: UnreachableBundleClient(), establisher: FixedSessions(exists: true),
            crypto: ReadableCrypto(), keyChangeLog: OneKeyChange(), transport: ScriptedTransport(),
            tokens: FakeAccessTokens())
        let window = try TestWindow(ChatThreadView(model: model, signedInAgain: 0, syncCount: 0))
        defer { window.close() }

        let lines = try await window.lines(showing: "security keys changed")

        #expect(lines.contains("hello"))
    }

    @Test func earlierMessages_showTheLineAboveTheConversations() async throws {
        let window = try TestWindow(list(repository: try repositoryWithAMessage()))
        defer { window.close() }

        let lines = try await window.lines(showing: Self.earlierMessages)

        try expect(Self.earlierMessages, above: "hello", in: lines)
    }

    @Test func earlierMessages_withNoConversations_showTheLineAboveTheEmptyState() async throws {
        let window = try TestWindow(list(repository: try WatchedRepository()))
        defer { window.close() }

        let lines = try await window.lines(showing: Self.earlierMessages)

        try expect(Self.earlierMessages, above: "No conversations yet", in: lines)
    }

    /// It shows only once, so it must not wait below the fold for someone to scroll.
    @Test func earlierMessages_atTheLargestTextSizeWithAnError_showWithoutScrolling() async throws {
        let window = try TestWindow(
            list(repository: try WatchedRepository(), outcome: .skippedUndecryptable(count: 3)),
            textSize: .accessibilityExtraExtraExtraLarge)
        defer { window.close() }

        let lines = try await window.lines(showing: "before you signed")

        #expect(lines.contains { $0.contains("were skipped") })
    }

    private func expect(_ upper: String, above lower: String, in lines: [String]) throws {
        let upperLine = try #require(lines.firstIndex { $0.contains(upper) })
        let lowerLine = try #require(lines.firstIndex { $0.contains(lower) })
        #expect(upperLine < lowerLine)
    }

    private func repositoryWithAMessage() throws -> WatchedRepository {
        let repository = try WatchedRepository()
        try repository.save(StoredMessage(
            messageId: "m1", conversationId: ConversationKey.of(["alice", "bob"]), peerSub: "bob", isMine: false,
            sentAt: Date(timeIntervalSince1970: 10), body: "hello", status: .sent))
        return repository
    }

    private func list(
        repository: WatchedRepository, outcome: BacklogSyncOutcome = .completed
    ) -> ConversationListView {
        ConversationListView(
            lookup: FixedLookup(result: .failure(.notFound)),
            connections: ChatConnections(
                services: ChatConnection.Services(
                    mySub: "alice", myDeviceId: 1, repository: repository, bundleClient: UnreachableBundleClient(),
                    establisher: FixedSessions(exists: true), crypto: ReadableCrypto(), tokens: FakeAccessTokens(),
                    background: WatchedBackgroundTime()),
                clock: ManualClock(), makeTransport: { ScriptedTransport() }),
            crypto: ReadableCrypto(), keyChangeLog: NoKeyChanges(), repository: repository, mySub: "alice",
            backlogSync: EarlierMessagesSync(outcome: outcome), tokens: FakeAccessTokens(), signedInAgain: 0,
            settleDelay: .seconds(3600))
    }
}

private struct OneKeyChange: KeyChangeReading {
    func changes(peerSub: String) throws -> [KeyChange] {
        [KeyChange(id: "change", peerSub: peerSub, noticedAt: Date(timeIntervalSince1970: 20))]
    }
}

/// Finds messages from before a reinstall.
private struct EarlierMessagesSync: BacklogSyncing {
    let outcome: BacklogSyncOutcome

    func sync() async -> BacklogSyncResult {
        BacklogSyncResult(outcome: outcome, explainsEarlierMessages: true)
    }
}
