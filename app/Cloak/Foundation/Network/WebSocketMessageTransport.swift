import Foundation
import os

/// Errors surfaced by ``WebSocketMessageTransport``.
enum WebSocketTransportError: Error {
    /// `send` was called before `connect` established the socket.
    case notConnected
}

/// Real `MessageTransport` over `URLSessionWebSocketTask`, isolated as an actor
/// (keel-ios:concurrency, keel-ios:api-and-errors).
/// Reconnection, backoff, and the persisted offline outbox (keel-ios:api-and-errors) are later slices.
actor WebSocketMessageTransport: MessageTransport {
    private static let log = Log.logger(category: "transport")

    private let url: URL
    private var task: URLSessionWebSocketTask?
    private var continuation: AsyncThrowingStream<MessageEnvelope, Error>.Continuation?

    init(url: URL) { self.url = url }

    func connect(accessToken: String) async throws {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let task = URLSession(configuration: .default).webSocketTask(with: request)
        self.task = task
        task.resume()
        receiveLoop()
    }

    func send(_ envelope: MessageEnvelope) async throws {
        // Throw rather than silently no-op if the socket isn't up yet — otherwise the caller would
        // report a message as "sent" that never left the device (false success / silent data loss).
        guard let task else { throw WebSocketTransportError.notConnected }
        try await task.send(.string(envelope.jsonText()))
    }

    func inbound() async -> AsyncThrowingStream<MessageEnvelope, Error> {
        AsyncThrowingStream { continuation in self.continuation = continuation }
    }

    func disconnect() {
        task?.cancel(with: .goingAway, reason: nil)
        continuation?.finish()
    }

    private func receiveLoop() {
        task?.receive { [weak self] result in
            guard let self else { return }
            Task { await self.handle(result) }
        }
    }

    private func handle(_ result: Result<URLSessionWebSocketTask.Message, Error>) {
        switch result {
        case let .success(message):
            // A frame that is not an envelope is ignored (messaging spec), but never silently: the drop is
            // logged by its kind only, never its content (ciphertext and routing stay out of logs).
            switch message {
            case let .string(text):
                do {
                    continuation?.yield(try MessageEnvelope.decode(text: text))
                } catch {
                    let kind = Log.kind(of: error)
                    Self.log.error("Dropped an undecodable inbound WebSocket frame \(kind, privacy: .public)")
                }
            case .data:
                Self.log.error("Dropped a binary inbound WebSocket frame")
            @unknown default:
                Self.log.error("Dropped an inbound WebSocket frame of unknown type")
            }
            receiveLoop()                                 // keep listening for the next frame
        case let .failure(error):
            // Surface the failure (dropped connection, rejected upgrade / 401, expired token) to the
            // consumer instead of silently going deaf. Reconnection/backoff is a later slice (keel-ios:api-and-errors).
            continuation?.finish(throwing: error)
        }
    }
}
