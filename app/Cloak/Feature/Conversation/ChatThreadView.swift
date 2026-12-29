import SwiftUI

/// Chat thread screen: a scrollable list of message bubbles and a compose bar.
///
/// Pure view — all behaviour lives in ``ChatThreadViewModel`` (verified by units);
/// excluded from coverage (keel-ios:testing).
struct ChatThreadView: View {
    private static let sendTitle: LocalizedStringResource = "Send"

    @State var model: ChatThreadViewModel
    @State var composer = Composer()
    var announce: @MainActor (String) -> Void = ConnectingLineView.announce
    @State private var isOnScreen = false
    /// The end of the list at the last scroll to it.
    @State private var scrolledEnd: ListEnd?
    @State private var scrolls = 0
    @State private var isScrolling = false
    /// Whether the last message's bubble ends within the visible part, so that the list is at its end.
    @State private var isAtEnd = false
    @State private var listHeight: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            ListWithLinesView(hasLines: model.hasLines) {
                messageList
            } lines: {
                if let notice = model.unopenedNotice {
                    UnopenedNoticeView(
                        text: notice, isInFront: isInFront, takeAnnouncement: model.takeUnopenedAnnouncement,
                        announce: announce, visibilityChanged: model.unopenedNoticeChanged)
                }
                if let error = model.error { ProblemTextView(text: Text(error)) }
                if model.showsConnecting {
                    ConnectingLineView(
                        isInFront: isInFront, takeAnnouncement: model.takeConnectingAnnouncement, announce: announce)
                }
            }
            composeBar
        }
        .navigationTitle("Chat")
        .navigationBarTitleDisplayMode(.inline)
        .task { model.open() }
        .onAppear { isOnScreen = true }
        .onDisappear { isOnScreen = false }
        .onChange(of: isInFront, initial: true) { model.screenChanged(isInFront: isInFront) }
    }

    private var isInFront: Bool { isOnScreen && model.isAppInFront() }

    private var messageList: some View {
        let items = ChatTimeline.items(
            for: model.bubbles, keyChanges: model.keyChanges, formatter: MessageDateFormatter())
        return ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: a lazy stack guesses the height of the rows it has not drawn. After a message taller than
                // the screen the scroll missed the end, and with VoiceOver on it never ended and the app hung.
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(items) { item in
                        switch item {
                        case .dayHeader(let id, let label):
                            DayHeaderView(label: label).id(id)
                        case .keyChange(let id):
                            NoticeTextView(text: Text(ChatTimeline.keyChangeNotice))
                                .padding(.vertical, 8)
                                .id(id)
                        case .message(let bubble, let time, let showsStatus):
                            ChatBubbleView(
                                bubble: bubble, time: time, state: showsStatus ? bubble.state : nil,
                                tryAgain: { model.tryAgain(bubble.id) },
                                end: bubble.id == items.last?.id
                                    ? ListBottom(height: listHeight) { isAtEnd = $0 } : nil)
                                .id(bubble.id)
                        }
                    }
                }
                .padding()
            }
            .coordinateSpace(.named(ListBottom.space))
            .background(GeometryReader { list in
                Color.clear.onChange(of: list.size.height, initial: true) { listHeight = $1 }
            })
            .modifier(AnimatedValue(value: Double(scrolls)))
            .onChange(of: ListEnd(items)) { scrollToEnd(of: items, with: proxy) }
            .onChange(of: isScrolling) { scrollToEnd(of: items, with: proxy) }
        }
    }

    /// SwiftUI drops a scroll that is asked for while an animated one is moving, so rows added meanwhile wait for its
    /// end. `scrollTo` does not count as an animation, whose completion would come at once, so a count of the scrolls
    /// is animated alongside it. The completion comes when that animation ends, not the scroll. It was measured to come
    /// after the scroll's own end, and this code depends on that.
    private func scrollToEnd(of items: [ChatTimelineItem], with proxy: ScrollViewProxy) {
        let end = ListEnd(items)
        guard !isScrolling, end != scrolledEnd, let lastId = end.lastId else { return }
        // The same rows: only "Try again" came or went. Its coming is shown to whoever is at the end, and nothing else
        // moves whoever reads older messages.
        if let scrolledEnd, end.hasSameRows(as: scrolledEnd), !(end.offersTryAgain && isAtEnd) {
            self.scrolledEnd = end
            return
        }
        isScrolling = true
        withAnimation {
            proxy.scrollTo(lastId, anchor: .bottom)
            scrolledEnd = end
            scrolls += 1
        } completion: {
            isScrolling = false
        }
    }

    private var composeBar: some View {
        VStack(spacing: 4) {
            if let notice = composer.notice {
                NoticeTextView(text: Text(notice))
                    .onChange(of: isInFront, initial: true) {
                        if isInFront, let text = composer.takeAnnouncement() { announce(text) }
                    }
            }
            HStack(spacing: 8) {
                TextField("Message", text: $composer.draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { sendDraft() }
                // The button lies over its hidden symbol, so that its larger target does not make the bar taller.
                sendSymbol.hidden().overlay { sendButton }
            }
        }
        .padding()
        .background(.regularMaterial)
    }

    private var sendSymbol: some View { Image(systemName: "arrow.up.circle.fill").font(.title2) }

    private var sendButton: some View {
        Button(action: sendDraft) {
            sendSymbol
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        // A tint, not a foreground style, which would look the same while disabled.
        .tint(.purple)
        .disabled(!composer.canSend)
        .accessibilityLabel(Text(Self.sendTitle))
    }

    private func sendDraft() {
        composer.send { model.send($0) }
    }
}

// MARK: - ListEnd

/// What the list's end is like. It scrolls there for a row more or another row last, as when a message is tried
/// again, and for "Try again" appearing under the last one.
private struct ListEnd: Equatable {
    let rows: Int
    let lastId: String?
    let offersTryAgain: Bool

    init(_ items: [ChatTimelineItem]) {
        rows = items.count
        lastId = items.last?.id
        if case .message(let bubble, _, _) = items.last {
            offersTryAgain = bubble.state == .notSent(canTryAgain: true)
        } else {
            offersTryAgain = false
        }
    }

    func hasSameRows(as other: ListEnd) -> Bool { rows == other.rows && lastId == other.lastId }
}

// MARK: - ListBottom

/// The bottom of the visible part of the list, for the last bubble to say whether it ends above it.
struct ListBottom {
    static let space = "messages"
    /// The list still counts as at its end when a line under the compose bar has taken this much of it.
    private static let slack: CGFloat = 44

    let height: CGFloat
    let report: (Bool) -> Void

    func watch() -> some View {
        GeometryReader { bubble in
            Color.clear.onChange(
                of: bubble.frame(in: .named(Self.space)).maxY <= height + Self.slack, initial: true
            ) { report($1) }
        }
    }
}

// MARK: - AnimatedValue

/// Shows nothing: gives SwiftUI a value to animate, so that the animation has a duration.
private struct AnimatedValue: ViewModifier, Animatable {
    var value: Double

    nonisolated var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    func body(content: Content) -> some View { content }
}

// MARK: - DayHeaderView

private struct DayHeaderView: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - ChatBubbleView

/// The time (and, where shown, the state's glyph + label) sits inside the bubble on its own line
/// beneath the text, right-aligned. "Try again" sits under the bubble.
struct ChatBubbleView: View {
    private static let tryAgainTitle: LocalizedStringResource = "Try again"

    let bubble: ChatBubble
    let time: String
    let state: OutgoingState?
    let tryAgain: () -> Void
    /// Given to the last message only.
    let end: ListBottom?

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            HStack {
                if bubble.isMine { Spacer(minLength: 48) }
                BubbleContentLayout(spacing: 2) {
                    Text(bubble.text)
                    metadata
                }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(bubble.isMine ? Color(.brandPrimary) : Color(.systemGray5))
                    .foregroundStyle(bubble.isMine ? Color.white : Color.primary)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(accessibilityText)
                    .background { end?.watch() }
                if !bubble.isMine { Spacer(minLength: 48) }
            }
            if state == .notSent(canTryAgain: true) { tryAgainButton }
        }
    }

    private var tryAgainButton: some View {
        Button(action: tryAgain) {
            Text(Self.tryAgainTitle)
                .font(.footnote.weight(.semibold))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .foregroundStyle(Color(.textAction))
        // Several can be on the screen. Made a string first, because `Text` would take the asterisks and links in the
        // message for formatting.
        .accessibilityLabel(Text(String(localized: LocalizedStringResource("Try again, \(bubble.text)"))))
    }

    /// At large text sizes the time and the state do not fit side by side.
    private var metadata: some View {
        ViewThatFits(in: .horizontal) {
            // Its ideal size, or a label in it wraps although the other layout would fit.
            HStack(spacing: 4) { timeAndState }.fixedSize()
            VStack(alignment: .trailing, spacing: 2) { timeAndState }
        }
        .font(.caption2)
    }

    @ViewBuilder private var timeAndState: some View {
        Text(time)
            .foregroundStyle(bubble.isMine ? Color.white.opacity(0.75) : Color.secondary)
        if let state { MessageStateView(state: state) }
    }

    private var accessibilityText: String {
        [bubble.text, time, state.map { String(localized: $0.label) }].compactMap { $0 }.joined(separator: ", ")
    }
}

// MARK: - BubbleContentLayout

/// Stacks the text above the metadata line: as wide as the wider of the two (text still wraps at the
/// offered width), text left-aligned, metadata right-aligned. A `VStack` can't do both without
/// either stretching every bubble to full width or stopping long text from wrapping.
private struct BubbleContentLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let text = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let meta = subviews[1].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: max(text.width, meta.width), height: text.height + spacing + meta.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let text = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: text.height))
        subviews[1].place(
            at: CGPoint(x: bounds.maxX, y: bounds.maxY), anchor: .bottomTrailing,
            proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

// MARK: - MessageStateView

/// Glyph + text label per the design system's message-status table — colour is never the only
/// signal. Tuned for legibility on the purple outgoing bubble, where a state always appears.
private struct MessageStateView: View {
    let state: OutgoingState

    var body: some View {
        HStack(spacing: 2) {
            glyph
            Text(state.label)
        }
        .foregroundStyle(state.isNotSent ? Color.white : Color.white.opacity(0.75))
    }

    @ViewBuilder private var glyph: some View {
        switch state {
        case .waiting:
            Image(systemName: "clock")
        case .sending:
            Image(systemName: "circle").foregroundStyle(Color.white.opacity(0.6))
        case .sent:
            Image(systemName: "circle").foregroundStyle(Color(red: 0.53, green: 0.94, blue: 0.67))
        case .notSent:
            Image(systemName: "exclamationmark.circle.fill").symbolRenderingMode(.palette)
                .foregroundStyle(Color.white, Color.red)
        }
    }
}
