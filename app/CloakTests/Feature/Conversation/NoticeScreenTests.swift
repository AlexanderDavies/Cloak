import SwiftUI
import Testing
import UIKit
@testable import Cloak

/// The texts about changed keys and earlier messages on the real screens, read from their pixels.
@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor struct NoticeScreenTests {
    private static let earlierMessages = "Messages from before you signed in on this iPhone"

    @Test func keyChange_showsTheNoticeInTheChat() async throws {
        let repository = try repositoryWithAMessage()
        let model = ChatThreadViewModel(
            recipient: ResolvedRecipient(sub: "bob", deviceId: 1), myDeviceId: 1, repository: repository,
            mySub: "alice", bundleClient: UnreachableBundleClient(), establisher: FixedSessions(exists: true),
            crypto: ReadableCrypto(), keyChangeLog: OneKeyChange(), transport: ScriptedTransport(),
            tokens: FakeAccessTokens())
        let window = try TestWindow(ChatThreadView(model: model, signedInAgain: 0, syncCount: 0))
        defer { window.close() }

        _ = try await window.text(showing: "hello", "security keys changed")
    }

    @Test func earlierMessages_showTheLineAboveTheConversations() async throws {
        let window = try TestWindow(list(repository: try repositoryWithAMessage()))
        defer { window.close() }

        try await expect(Self.earlierMessages, above: "hello", in: window)
    }

    @Test func earlierMessages_withNoConversations_showTheLineAboveTheEmptyState() async throws {
        let window = try TestWindow(list(repository: try WatchedRepository()))
        defer { window.close() }

        try await expect(Self.earlierMessages, above: "No conversations yet", in: window)
    }

    /// It shows only once, so it must not wait below the fold for someone to scroll.
    @Test func earlierMessages_atTheLargestTextSizeWithAnError_showWithoutScrolling() async throws {
        let window = try TestWindow(
            list(repository: try WatchedRepository(), outcome: .skippedUndecryptable(count: 3)),
            textSize: .accessibilityExtraExtraExtraLarge)
        defer { window.close() }

        // Its first words and its last.
        _ = try await window.text(showing: Self.earlierMessages, "be shown here", "were skipped")
    }

    private func expect(_ upper: String, above lower: String, in window: TestWindow) async throws {
        let text = try await window.text(showing: upper, lower)
        let upperRange = try #require(text.range(of: upper))
        let lowerRange = try #require(text.range(of: lower))
        #expect(upperRange.lowerBound < lowerRange.lowerBound, "\(text)")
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
