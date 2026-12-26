/// The signed-in user's chat connections, one per contact. Opening a chat again gets the connection still finishing;
/// one that has ended is forgotten, so the next opening makes a new one.
@MainActor
final class ChatConnections {
    private let services: ChatConnection.Services
    private let clock: any Clock<Duration>
    private let makeTransport: () -> any MessageTransport
    private var current: [ResolvedRecipient: ChatConnection] = [:]

    /// - Parameter clock: times the wait for the server's receipts.
    init(
        services: ChatConnection.Services, clock: any Clock<Duration>,
        makeTransport: @escaping () -> any MessageTransport
    ) {
        self.services = services
        self.clock = clock
        self.makeTransport = makeTransport
    }

    func connection(for recipient: ResolvedRecipient) -> ChatConnection {
        if let connection = current[recipient] { return connection }
        let connection = ChatConnection(
            recipient: recipient, services: services, transport: makeTransport(), clock: clock,
            onEnd: { [weak self] in self?.current[recipient] = nil })
        current[recipient] = connection
        return connection
    }

    /// Closes every connection; see ``ChatConnection/close()``.
    func endAll() {
        // A copy, because each connection removes itself as it ends.
        for connection in Array(current.values) { connection.close() }
    }
}
