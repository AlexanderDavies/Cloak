@testable import Cloak

extension ConversationListView {
    /// The real conversation list, for alice, over fakes that reach nobody.
    static func onFakes(
        repository: WatchedRepository, sync: any BacklogSyncing,
        unopened: any UnopenedMessageStore = FakeUnopenedMessages(),
        signOut: @escaping () async throws -> Void = {}
    ) -> ConversationListView {
        ConversationListView(
            lookup: FixedLookup(result: .failure(.notFound)),
            connections: ChatConnections(
                services: ChatConnection.Services(
                    mySub: "alice", myDeviceId: 1, repository: repository, bundleClient: UnreachableBundleClient(),
                    establisher: FixedSessions(exists: true), crypto: ReadableCrypto(), tokens: FakeAccessTokens(),
                    background: WatchedBackgroundTime()),
                clock: ManualClock(), makeTransport: { ScriptedTransport() }),
            receiver: FakeMessageReceiver(repository), keyChangeLog: NoKeyChanges(), repository: repository,
            mySub: "alice", backlogSync: sync, unopened: unopened, tokens: FakeAccessTokens(),
            signedInAgain: 0, signOut: signOut, settleDelay: .seconds(3600))
    }
}
