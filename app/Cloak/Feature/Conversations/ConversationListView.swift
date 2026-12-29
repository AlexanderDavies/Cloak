import SwiftUI

/// Home screen: the conversation list, populated from local encrypted history. Routes the user to
/// start a new conversation (→ start-conversation → chat thread) or into an existing one. Navigation
/// is owned here so the three screens form a single self-contained unit inside a `NavigationStack`.
/// Pure UI wiring — excluded from coverage; behaviour lives in `ConversationListViewModel`.
struct ConversationListView: View {
    // Messaging dependencies injected from the composition root (keel-ios:architecture).
    let lookup: any UserLookupClient
    let messaging: Messaging
    let keyChangeLog: any KeyChangeReading
    let repository: any MessageRepository
    let mySub: String
    /// Gives each network call a current access token (keel-ios:auth-and-security).
    let tokens: any AccessTokens
    /// Changes when the user has signed in again, for messaging and the screens opened here to catch up.
    let signedInAgain: Int
    private let unopened: any UnopenedMessageStore
    /// Whether the user can see the app's screens. Reads observable state.
    private let isAppInFront: @MainActor () -> Bool
    private let announce: @MainActor (String) -> Void
    private let clock: any Clock<Duration>

    @State private var model: ConversationListViewModel
    @State private var signOutModel: SignOutViewModel
    @State private var navigation: ConversationNavigation
    @State private var isOnScreen = false

    init(
        lookup: any UserLookupClient,
        messaging: Messaging,
        keyChangeLog: any KeyChangeReading,
        repository: any MessageRepository,
        mySub: String,
        unopened: any UnopenedMessageStore,
        expiry: any ExpiryStore,
        tokens: any AccessTokens,
        signedInAgain: Int,
        isAppInFront: @escaping @MainActor () -> Bool,
        announce: @escaping @MainActor (String) -> Void = ConnectingLineView.announce,
        clock: any Clock<Duration> = ContinuousClock(),
        now: @escaping () -> Date = { Date() },
        signOut: @escaping () async throws -> Void
    ) {
        self.lookup = lookup
        self.messaging = messaging
        self.keyChangeLog = keyChangeLog
        self.repository = repository
        self.mySub = mySub
        self.tokens = tokens
        self.signedInAgain = signedInAgain
        self.unopened = unopened
        self.isAppInFront = isAppInFront
        self.announce = announce
        self.clock = clock
        let navigation = ConversationNavigation()
        let signOutModel = SignOutViewModel(signOut: signOut)
        _navigation = State(initialValue: navigation)
        _signOutModel = State(initialValue: signOutModel)
        _model = State(initialValue: ConversationListViewModel(
            repository: repository, messaging: messaging, unopened: unopened, expiry: expiry, clock: clock,
            // The objects themselves, which say at once what the screen hears of only with its next frame.
            isAppInFront: { navigation.path.isEmpty && signOutModel.isIdle && isAppInFront() }, now: now))
    }

    var body: some View {
        NavigationStack(path: $navigation.path) {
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
                                navigation.path = [.thread(recipient)]
                            })
                    case .thread(let recipient):
                        ChatThreadView(
                            model: ChatThreadViewModel(
                                recipient: recipient,
                                repository: repository,
                                mySub: mySub,
                                keyChangeLog: keyChangeLog,
                                messaging: messaging,
                                unopened: unopened,
                                clock: clock,
                                // Going back takes the route away while the chat is still moving off the screen.
                                isAppInFront: { [navigation, isAppInFront] in
                                    navigation.path.last == route && isAppInFront()
                                }),
                            announce: announce)
                    }
                }
        }
        // On the stack, which stays while a chat covers the list. `onChange` ignores the value it starts with.
        .onChange(of: signedInAgain) { messaging.signedInAgain() }
        .onChange(of: isInFront, initial: true) { model.screenChanged(isInFront: isInFront) }
        .onChange(of: navigation.path.isEmpty) { if !navigation.path.isEmpty { model.screenLeft() } }
    }

    /// Whether the user can see the list, with nothing over it.
    private var isInFront: Bool { isOnScreen && model.isAppInFront() }

    // MARK: - List content

    private var conversationList: some View {
        ListWithLinesView(hasLines: model.hasLines) {
            // On the list alone, or the lines could be pulled down too.
            conversations.refreshable { await model.refresh() }
        } lines: {
            lines
        }
        // Attached to the list content, not to the NavigationStack: the stack never disappears, so
        // a modifier there runs once per app launch and the list would still read "No conversations
        // yet" after coming back from a thread. The content does re-appear on pop.
        .onAppear {
            model.open()
            isOnScreen = true
        }
        .onDisappear { isOnScreen = false }
        .navigationTitle("Chats")
        .toolbar {
            // One group, which keeps this order: the gear is the rightmost.
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    navigation.path.append(.startConversation)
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

    @ViewBuilder private var conversations: some View {
        if model.conversations.isEmpty {
            // Scrolls so that it can be pulled down too, and at accessibility sizes.
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 24) {
                        if model.showsExpiryNotice { expiryNotice }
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
                if model.showsExpiryNotice || model.notice != nil {
                    Section {
                        if model.showsExpiryNotice { expiryNotice }
                        if let notice = model.notice { NoticeTextView(text: Text(notice)) }
                    }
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
    }

    /// The count first, because it must be seen to count as told.
    @ViewBuilder private var lines: some View {
        if let notice = model.unopenedNotice {
            UnopenedNoticeView(
                text: notice, isInFront: isInFront, takeAnnouncement: model.takeUnopenedAnnouncement,
                announce: announce, visibilityChanged: model.unopenedNoticeChanged)
        }
        if let error = model.error { ProblemTextView(text: Text(error)) }
        if model.showsSavingFailure {
            ProblemTextView(text: Text(ConversationListViewModel.savingFailure))
        }
        if model.showsConnecting {
            ConnectingLineView(
                isInFront: isInFront, takeAnnouncement: model.takeConnectingAnnouncement, announce: announce)
        }
    }

    private var expiryNotice: some View {
        NoticeTextView(text: Text(ConversationListViewModel.expiryNotice))
            .onEndVisibilityChange(perform: model.expiryNoticeChanged)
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

/// A single row: peer identity, last-message time, and preview, with a mark when that message was not sent.
/// There is no contact-lookup mechanism in this MVP (out of scope), so the row shows the peer's
/// raw `sub` rather than a resolved handle.
private struct ConversationRowView: View {
    let conversation: ConversationSummary
    @Environment(\.dynamicTypeSize) private var textSize

    /// At the largest sizes "Not sent" alone fills a line, which would leave out the message.
    private var previewLines: Int { conversation.isNotSent && textSize.isAccessibilitySize ? 3 : 1 }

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
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if conversation.isNotSent {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .accessibilityHidden(true)
                }
                preview
                    .foregroundStyle(.secondary)
                    .lineLimit(previewLines)
            }
            .font(.subheadline)
        }
    }

    private var preview: Text {
        guard conversation.isNotSent else { return Text(conversation.lastMessage) }
        // Made a string first, because `Text` would take the asterisks and links in the message for formatting.
        return Text(String(localized: LocalizedStringResource("Not sent: \(conversation.lastMessage)")))
    }
}

// MARK: - Navigation Route

/// Typed navigation destinations for the conversation feature. `Hashable` is required by
/// `NavigationStack(path:)` and `navigationDestination(for:)`.
private enum ConversationRoute: Hashable {
    case startConversation
    case thread(ResolvedRecipient)
}

/// The screens over the list. An object, so that the view models can ask it at any moment.
@MainActor @Observable
private final class ConversationNavigation {
    var path: [ConversationRoute] = []
}
