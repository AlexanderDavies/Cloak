import SwiftUI

/// Home screen: the conversation list, populated from local encrypted history. Routes the user to
/// start a new conversation (→ start-conversation → chat thread) or into an existing one. Navigation
/// is owned here so the three screens form a single self-contained unit inside a `NavigationStack`.
/// Pure UI wiring — excluded from coverage; behaviour lives in `ConversationListViewModel`.
struct ConversationListView: View {
    // Messaging dependencies injected from the composition root (keel-ios:architecture).
    let lookup: any UserLookupClient
    let connections: ChatConnections
    let receiver: any MessageReceiving
    let keyChangeLog: any KeyChangeReading
    let repository: any MessageRepository
    let mySub: String
    /// Gives each network call a current access token (keel-ios:auth-and-security).
    let tokens: any AccessTokens
    /// Changes when the user has signed in again, for this screen and those it opens to catch up.
    let signedInAgain: Int

    @State private var model: ConversationListViewModel
    @State private var signOutModel: SignOutViewModel
    @State private var path: [ConversationRoute] = []

    init(
        lookup: any UserLookupClient,
        connections: ChatConnections,
        receiver: any MessageReceiving,
        keyChangeLog: any KeyChangeReading,
        repository: any MessageRepository,
        mySub: String,
        backlogSync: any BacklogSyncing,
        unopened: any UnopenedMessageStore,
        tokens: any AccessTokens,
        signedInAgain: Int,
        signOut: @escaping () async throws -> Void,
        settleDelay: Duration = ConversationListViewModel.settleDelay
    ) {
        self.lookup = lookup
        self.connections = connections
        self.receiver = receiver
        self.keyChangeLog = keyChangeLog
        self.repository = repository
        self.mySub = mySub
        self.tokens = tokens
        self.signedInAgain = signedInAgain
        _model = State(initialValue: ConversationListViewModel(
            repository: repository, backlogSync: backlogSync, unopened: unopened, settleDelay: settleDelay))
        _signOutModel = State(initialValue: SignOutViewModel(signOut: signOut))
    }

    var body: some View {
        NavigationStack(path: $path) {
            conversationList
                .navigationDestination(for: ConversationRoute.self) { route in
                    switch route {
                    case .startConversation:
                        StartConversationView(
                            model: StartConversationViewModel(
                                lookup: lookup,
                                tokens: tokens),
                            signedInAgain: signedInAgain,
                            onReady: { recipient in
                                // Replace the start-conversation screen with the thread so the user
                                // lands directly at the thread when pressing back.
                                path = [.thread(recipient)]
                            })
                    case .thread(let recipient):
                        ChatThreadView(
                            model: ChatThreadViewModel(
                                recipient: recipient,
                                repository: repository,
                                mySub: mySub,
                                receiver: receiver,
                                keyChangeLog: keyChangeLog,
                                connections: connections),
                            signedInAgain: signedInAgain,
                            syncCount: model.syncCount)
                    }
                }
        }
        // On the stack, which stays while a chat covers the list. `onChange` ignores the value it starts with.
        .onChange(of: signedInAgain) { Task { await model.signedInAgain() } }
    }

    // MARK: - List content

    private var conversationList: some View {
        VStack(spacing: 0) {
            if model.conversations.isEmpty {
                // Scrolls so that it can be pulled down too, and at accessibility sizes.
                GeometryReader { proxy in
                    ScrollView {
                        VStack(spacing: 24) {
                            if let notice = model.notice { NoticeTextView(text: Text(notice)) }
                            emptyState.frame(maxHeight: .infinity)
                        }
                        .padding()
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    }
                }
            } else {
                List {
                    // Inside what scrolls, here and in the empty state, so large type never cuts it off.
                    if let notice = model.notice {
                        Section { NoticeTextView(text: Text(notice)) }
                    }
                    ForEach(model.conversations) { conversation in
                        NavigationLink(
                            value: ConversationRoute.thread(ResolvedRecipient(sub: conversation.peerSub, deviceId: 1))
                        ) {
                            ConversationRowView(conversation: conversation)
                        }
                    }
                }
            }
            if let errorText = model.error {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal)
                    .padding(.vertical, 4)
            }
        }
        // Attached to the list content, not to the NavigationStack: the stack never disappears, so
        // a modifier there runs once per app launch and the list would still read "No conversations
        // yet" after coming back from a thread. The content does re-appear on pop.
        .onAppear { model.load() }
        .task { await model.refreshOnAppear() }
        .refreshable { await model.refresh() }
        .navigationTitle("Chats")
        .toolbar {
            // One group, which keeps this order: the gear is the rightmost.
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    path.append(.startConversation)
                } label: {
                    Image(systemName: "square.and.pencil")
                }
                .accessibilityLabel("New conversation")
                settingsMenu
            }
        }
        .alert(Text(SignOutViewModel.confirmationTitle), isPresented: $signOutModel.isConfirming) {
            Button(role: .cancel) {} label: { Text(.cancel) }
            Button(role: SettingsOption.signOut.role) {
                Task { await signOutModel.confirm() }
            } label: {
                Text(SettingsOption.signOut.title)
            }
        } message: {
            Text(SignOutViewModel.confirmationMessage)
        }
        .alert(Text(SignOutViewModel.failureTitle), isPresented: $signOutModel.hasFailed) {
            Button {} label: { Text(.acknowledge) }
        } message: {
            Text(SignOutViewModel.failureMessage)
        }
    }

    private var settingsMenu: some View {
        Menu {
            ForEach(SettingsOption.allCases) { option in
                Button(role: option.role) { choose(option) } label: { Text(option.title) }
            }
        } label: {
            Image(systemName: "gearshape")
        }
        .accessibilityLabel(Text(.settings))
    }

    private func choose(_ option: SettingsOption) {
        switch option {
        case .signOut: signOutModel.isConfirming = true
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.shield")
                .font(.largeTitle)
                .foregroundStyle(.purple)
            Text("No conversations yet")
                .font(.headline)
            Text("Tap + to start a secure conversation.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
    }
}

private extension LocalizedStringResource {
    static let settings: LocalizedStringResource = "Settings"
    static let cancel: LocalizedStringResource = "Cancel"
    static let acknowledge: LocalizedStringResource = "OK"
}

// MARK: - ConversationRowView

/// A single row: peer identity, last-message time, and preview. There is no contact-lookup mechanism in
/// this MVP (out of scope), so the row shows the peer's raw `sub` rather than a resolved handle.
private struct ConversationRowView: View {
    let conversation: ConversationSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(conversation.peerSub)
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Text(MessageDateFormatter().listTimestamp(for: conversation.sentAt))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text(conversation.lastMessage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

// MARK: - Navigation Route

/// Typed navigation destinations for the conversation feature. `Hashable` is required by
/// `NavigationStack(path:)` and `navigationDestination(for:)`.
private enum ConversationRoute: Hashable {
    case startConversation
    case thread(ResolvedRecipient)
}
