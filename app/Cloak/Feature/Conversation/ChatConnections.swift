/// The signed-in user's chat connections, one per contact. Opening a chat again gets the connection still finishing;
/// one that has ended is forgotten, so the next opening makes a new one.
@MainActor
final class ChatConnections {
    private let services: ChatConnection.Services
    private let makeTransport: () -> any MessageTransport
    private var current: [ResolvedRecipient: ChatConnection] = [:]

    init(services: ChatConnection.Services, makeTransport: @escaping () -> any MessageTransport) {
        self.services = services
        self.makeTransport = makeTransport
    }

    func connection(for recipient: ResolvedRecipient) -> ChatConnection {
        if let connection = current[recipient] { return connection }
        let connection = ChatConnection(recipient: recipient, services: services, transport: makeTransport())
        connection.onEnd = { [weak self] in self?.current[recipient] = nil }
        current[recipient] = connection
        return connection
    }
}
