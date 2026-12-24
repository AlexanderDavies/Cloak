import Foundation
import os

/// Errors surfaced by ``WebSocketMessageTransport``.
enum WebSocketTransportError: Error {
    /// `send` or `inbound` was called without a connection.
    case notConnected
}

/// Real `MessageTransport` over `URLSessionWebSocketTask`, isolated as an actor
/// (keel-ios:concurrency, keel-ios:api-and-errors).
/// Reconnection, backoff, and the persisted offline outbox (keel-ios:api-and-errors) are later slices.
actor WebSocketMessageTransport: MessageTransport {
    private typealias Inbound = AsyncThrowingStream<MessageEnvelope, Error>.Continuation

    private static let log = Log.logger(category: "transport")
    /// How long the server may take to accept or refuse the connection. An open one is not limited by it.
    private static let openTimeout: TimeInterval = 15

    private let url: URL
    private var task: URLSessionWebSocketTask?
    private var continuation: Inbound?

    init(url: URL) { self.url = url }

    func connect(accessToken: String) async throws {
        var request = URLRequest(url: url, timeoutInterval: Self.openTimeout)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let task = URLSession(configuration: .default).webSocketTask(with: request)
        // Set before it is open, so a message sent meanwhile waits for the connection, or fails with it.
        self.task = task
        do {
            try await Self.open(task)
        } catch {
            if self.task === task { self.task = nil }
            try Task.checkCancellation()
            if let status = (task.response as? HTTPURLResponse)?.statusCode, status != 101 {
                throw HTTPStatusError(status: status)
            }
            throw error
        }
    }

    /// Starts `task` and returns once the server has accepted the connection. A ping would not do: its reply is not
    /// read while an earlier message waits to be received, and the server may send one at once.
    private static func open(_ task: URLSessionWebSocketTask) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                task.delegate = OpeningDelegate(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func send(_ envelope: MessageEnvelope) async throws {
        // Throw rather than silently no-op if the socket isn't up yet — otherwise the caller would
        // report a message as "sent" that never left the device (false success / silent data loss).
        guard let task else { throw WebSocketTransportError.notConnected }
        try await task.send(.string(envelope.jsonText()))
    }

    func inbound() async -> AsyncThrowingStream<MessageEnvelope, Error> {
        AsyncThrowingStream { continuation in
            guard let task else { return continuation.finish(throwing: WebSocketTransportError.notConnected) }
            self.continuation = continuation
            // Reading starts only now that someone listens; the socket keeps what arrived earlier.
            receiveLoop(task, continuation)
        }
    }

    func disconnect() {
        task?.cancel(with: .goingAway, reason: nil)
        continuation?.finish()
    }

    private func receiveLoop(_ task: URLSessionWebSocketTask, _ continuation: Inbound) {
        task.receive { [weak self] result in
            guard let self else { return }
            Task { await self.handle(result, from: task, continuation) }
        }
    }

    private func handle(_ result: Result<URLSessionWebSocketTask.Message, Error>,
                        from task: URLSessionWebSocketTask, _ continuation: Inbound) {
        switch result {
        case let .success(message):
            // A frame that is not an envelope is ignored (messaging spec), but never silently: the drop is
            // logged by its kind only, never its content (ciphertext and routing stay out of logs).
            switch message {
            case let .string(text):
                do {
                    continuation.yield(try MessageEnvelope.decode(text: text))
                } catch {
                    let kind = Log.kind(of: error)
                    Self.log.error("Dropped an undecodable inbound WebSocket frame \(kind, privacy: .public)")
                }
            case .data:
                Self.log.error("Dropped a binary inbound WebSocket frame")
            @unknown default:
                Self.log.error("Dropped an inbound WebSocket frame of unknown type")
            }
            receiveLoop(task, continuation)               // keep listening for the next frame
        case let .failure(error):
            // Surface the dropped connection to the consumer instead of silently going deaf.
            // Reconnection/backoff is a later slice (keel-ios:api-and-errors).
            continuation.finish(throwing: error)
        }
    }
}

/// Reports, once, whether a WebSocket task opened or failed to. The task keeps it until it completes.
private final class OpeningDelegate: NSObject, URLSessionWebSocketDelegate {
    private let waiting: OSAllocatedUnfairLock<CheckedContinuation<Void, any Error>?>

    init(_ continuation: CheckedContinuation<Void, any Error>) {
        waiting = OSAllocatedUnfairLock(initialState: continuation)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        finish(.success(()))
    }

    /// Also called when an open connection ends, which nobody waits for here: `receive` reports that.
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        finish(.failure(error ?? URLError(.badServerResponse)))
    }

    private func finish(_ result: Result<Void, any Error>) {
        let continuation = waiting.withLock { waiting in
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(with: result)
    }
}
