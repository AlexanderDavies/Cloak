import Foundation
import os

/// Real `MessageTransport` over `URLSessionWebSocketTask`, isolated as an actor
/// (keel-ios:concurrency, keel-ios:api-and-errors).
/// It is one connection: ``ServerConnection`` makes a new transport to connect again.
actor WebSocketMessageTransport: MessageTransport {
    private typealias Inbound = AsyncThrowingStream<InboundFrame, Error>.Continuation

    private static let log = Log.logger(category: "transport")
    /// How long the server may take to accept or refuse the connection. An open one is not limited by it.
    private static let openTimeout: TimeInterval = 15

    private let url: URL
    /// Leaks unless it is invalidated.
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var continuation: Inbound?

    init(url: URL) { self.url = url }

    func connect(accessToken: String) async throws {
        var request = URLRequest(url: url, timeoutInterval: Self.openTimeout)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let session = URLSession(configuration: .default)
        let task = session.webSocketTask(with: request)
        // Set before it is open, so a message sent meanwhile waits for the connection, or fails with it.
        self.session = session
        self.task = task
        do {
            try await Self.open(task)
        } catch {
            session.finishTasksAndInvalidate()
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
        // Attached before anything can cancel the task: a task that ends without its delegate never reports it.
        let opening = OpeningDelegate()
        task.delegate = opening
        try await withTaskCancellationHandler {
            task.resume()
            try await withCheckedThrowingContinuation { opening.outcome.deliver(to: $0) }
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

    func inbound() async -> AsyncThrowingStream<InboundFrame, Error> {
        AsyncThrowingStream { continuation in
            guard let task else { return continuation.finish(throwing: WebSocketTransportError.notConnected) }
            self.continuation = continuation
            // Reading starts only now that someone listens; the socket keeps what arrived earlier.
            receiveLoop(task, continuation)
        }
    }

    func ping() async throws {
        guard let task else { throw WebSocketTransportError.notConnected }
        let pong = FirstResult()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                pong.deliver(to: waiter)
                task.sendPing { error in pong.set(error.map { .failure($0) } ?? .success(())) }
            }
        } onCancel: {
            pong.set(.failure(CancellationError()))
        }
    }

    func disconnect() {
        task?.cancel(with: .goingAway, reason: nil)
        // Lets the close frame out first.
        session?.finishTasksAndInvalidate()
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
            // A frame that is neither an envelope nor a receipt is ignored (messaging spec), but never silently:
            // the drop is logged by its kind only, never its content (ciphertext and routing stay out of logs).
            switch message {
            case let .string(text):
                do {
                    continuation.yield(try InboundFrame.decode(text: text))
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
            // Surface the end of the connection to the consumer instead of silently going deaf. URLSession reports
            // 1012 (restart) as 1005, like a close frame without a code, so that counts as closed by the server.
            let closeCode = task.closeCode.rawValue
            Self.log.notice("The connection ended closeCode=\(closeCode, privacy: .public)")
            continuation.finish(throwing: WebSocketTransportError(closeCode: closeCode) ?? error)
        }
    }
}

/// Reports whether a WebSocket task opened or failed to.
private final class OpeningDelegate: NSObject, URLSessionWebSocketDelegate {
    let outcome = FirstResult()

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        outcome.set(.success(()))
    }

    /// Also called when an open connection ends, which nobody waits for here: `receive` reports that.
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        outcome.set(.failure(error ?? URLError(.badServerResponse)))
    }
}
