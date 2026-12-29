import Foundation
import Observation

/// Why an open connection ended without being asked to.
enum ConnectionLoss: Equatable, Sendable {
    /// The server closed it, perhaps because of a message.
    case closedByServer
    /// Any other end: the network, a server that goes away or cannot store messages for now, or no answer to a check.
    case lost
}

/// The app's one connection to the server. From ``start()`` until ``stop()`` or ``end()`` it connects again by itself,
/// waiting longer after each failure, and checks an open connection every 30 seconds.
///
/// Each attempt has its own transport and is `current` until it fails, is lost or is closed. Whatever was still under
/// way for it by then checks that before acting, so it cannot affect a later attempt. An attempt ends by itself:
/// `MessageTransport.connect` and `AccessTokens` never wait forever.
@MainActor
@Observable
final class ServerConnection {
    enum State: Equatable {
        /// Stopped, or waiting before the next attempt.
        case closed
        case connecting, open
    }

    @MainActor
    private final class Attempt {
        let transport: any MessageTransport
        /// The network has returned or the user has signed in again since it began, so its failure may belong to how
        /// things were before. Once open, it is set only while the connection is checked because the network returned.
        var isMadeAgainIfItFails = false

        init(transport: any MessageTransport) { self.transport = transport }
    }

    /// A ping without an answer yet. Everyone who checks meanwhile shares it.
    private struct Check {
        let answer: FirstResult
        let result: Task<Bool, Never>
    }

    private static let log = Log.logger(category: "transport")
    /// The time between pings, and how long a connection must last for the backoff to start again: a server that
    /// accepts connections and closes them at once is not hammered.
    private static let pingInterval = Duration.seconds(30)
    private static let pongLimit = Duration.seconds(5)
    private static let longAway = Duration.seconds(3)

    private(set) var state = State.closed
    /// Started, and not open for 3 seconds.
    private(set) var hasBeenAwayLong = false
    @ObservationIgnored var onOpen: (@MainActor () -> Void)?
    /// Called once for each connection that was open, unless it was stopped or ended. A failed attempt was not open, so
    /// it shows only in ``state`` and ``hasBeenAwayLong``.
    @ObservationIgnored var onLoss: (@MainActor (ConnectionLoss) -> Void)?
    /// Called with one frame at a time, also across connections, so it must be short: the frames after it wait, and a
    /// close by the server is reported only after every frame received before it has been handled.
    @ObservationIgnored var onFrame: (@MainActor (InboundFrame) async -> Void)?

    private let makeTransport: () -> any MessageTransport
    private let tokens: any AccessTokens
    private let network: any NetworkReturn
    private let clock: any Clock<Duration>
    @ObservationIgnored private var backoff: Backoff
    @ObservationIgnored private var isStarted = false
    @ObservationIgnored private var isEnded = false
    /// Connecting or open; `nil` while `closed`.
    @ObservationIgnored private var current: Attempt?
    /// Connects and reads for the latest attempt. A test awaits it to know that the attempt is done.
    @ObservationIgnored private(set) var run: Task<Void, Never>?
    /// The wait before the next attempt.
    @ObservationIgnored private(set) var nextAttempt: Task<Void, Never>?
    @ObservationIgnored private var handling: Task<Void, Never>?
    @ObservationIgnored private var pinging: Task<Void, Never>?
    @ObservationIgnored private var pendingCheck: Check?
    @ObservationIgnored private var awayTimer: Task<Void, Never>?
    @ObservationIgnored private var networkReturns: Task<Void, Never>?

    init(makeTransport: @escaping () -> any MessageTransport, tokens: any AccessTokens, network: any NetworkReturn,
         clock: any Clock<Duration>, backoff: Backoff) {
        self.makeTransport = makeTransport
        self.tokens = tokens
        self.network = network
        self.clock = clock
        self.backoff = backoff
    }

    // MARK: - Starting and stopping

    /// Connects at once. Does nothing when already started.
    func start() {
        guard !isStarted, !isEnded else { return }
        isStarted = true
        let returns = network.returns()
        networkReturns = Task {
            for await _ in returns { await networkReturned() }
        }
        startAwayTimer()
        connect()
    }

    /// Closes the connection, without calling ``onLoss``, until ``start()``.
    func stop() {
        isStarted = false
        networkReturns?.cancel()
        nextAttempt?.cancel()
        nextAttempt = nil
        endAway()
        closeCurrent()
    }

    /// Like ``stop()``, for good.
    func end() {
        isEnded = true
        stop()
    }

    /// Skips the wait before the next attempt, if there is one.
    func connectNow() {
        guard isStarted, current == nil else { return }
        connect()
    }

    /// An attempt in progress may be the ended sign-in's.
    func signedInAgain() { connectForNewReason() }

    /// An open connection may have been made over the network that is gone, so it is checked at once rather than with
    /// the next ping. If it ends meanwhile, another follows at once.
    private func networkReturned() async {
        guard state == .open, let current else { return connectForNewReason() }
        current.isMadeAgainIfItFails = true
        if await check() { current.isMadeAgainIfItFails = false }
    }

    /// Like ``connectNow()``. If an attempt is in progress and fails, another follows at once.
    private func connectForNewReason() {
        if state == .connecting { current?.isMadeAgainIfItFails = true }
        connectNow()
    }

    // MARK: - Connecting and reading

    private func connect() {
        nextAttempt?.cancel()
        nextAttempt = nil
        let attempt = Attempt(transport: makeTransport())
        current = attempt
        state = .connecting
        run = Task { await connectAndRead(attempt) }
    }

    private func connectAndRead(_ attempt: Attempt) async {
        do {
            // Retried once after a 401, with a renewed token.
            try await tokens.authorized { token in
                try await self.connect(attempt, accessToken: token)
            }
        } catch {
            return failed(attempt, error)
        }
        // Closed while the server was answering, so perhaps before there was anything to disconnect.
        guard isCurrent(attempt) else { return await attempt.transport.disconnect() }
        let frames = await attempt.transport.inbound()
        guard isCurrent(attempt) else { return }
        attempt.isMadeAgainIfItFails = false
        opened()
        do {
            for try await frame in frames { await handle(frame, from: attempt) }
            lost(attempt, as: .lost)
        } catch WebSocketTransportError.closedByServer {
            lost(attempt, as: .closedByServer)
        } catch {
            lost(attempt, as: .lost)
        }
    }

    /// Waiting for a token takes time, in which the attempt can be closed.
    private func connect(_ attempt: Attempt, accessToken: String) async throws {
        guard isCurrent(attempt) else { throw CancellationError() }
        try await attempt.transport.connect(accessToken: accessToken)
    }

    private func opened() {
        state = .open
        endAway()
        pinging = Task {
            while await waited(Self.pingInterval) {
                backoff.reset()
                _ = await check()
            }
        }
        onOpen?()
    }

    private func failed(_ attempt: Attempt, _ error: any Error) {
        guard isCurrent(attempt) else { return }
        Self.log.notice("Connecting failed \(Log.kind(of: error), privacy: .public)")
        closeCurrent()
        connectAgain(after: attempt)
    }

    private func lost(_ attempt: Attempt, as loss: ConnectionLoss) {
        guard isCurrent(attempt) else { return }
        Self.log.notice("Connection lost byServer=\(loss == .closedByServer, privacy: .public)")
        closeCurrent()
        startAwayTimer()
        connectAgain(after: attempt)
        // Last, so that whoever hears of it can stop or connect.
        onLoss?(loss)
    }

    private func connectAgain(after attempt: Attempt) {
        guard !attempt.isMadeAgainIfItFails else { return connect() }
        let delay = backoff.next()
        nextAttempt = Task {
            guard await waited(delay) else { return }
            connect()
        }
    }

    private func closeCurrent() {
        guard let attempt = current else { return }
        current = nil
        state = .closed
        run?.cancel()
        pinging?.cancel()
        pendingCheck?.answer.set(.failure(CancellationError()))
        pendingCheck = nil
        Task { await attempt.transport.disconnect() }
    }

    private func isCurrent(_ attempt: Attempt) -> Bool { current === attempt }

    /// In a task of its own, so that closing the connection does not cancel saving a message half-way.
    private func handle(_ frame: InboundFrame, from attempt: Attempt) async {
        let earlier = handling
        let task = Task {
            // It may be the last frame of an earlier connection, still being handled.
            await earlier?.value
            guard isCurrent(attempt) else { return }
            await onFrame?(frame)
        }
        handling = task
        await task.value
    }

    // MARK: - Sending and checking

    /// Throws `WebSocketTransportError.notConnected` unless open.
    func send(_ envelope: MessageEnvelope) async throws {
        guard state == .open, let current else { throw WebSocketTransportError.notConnected }
        try await current.transport.send(envelope)
    }

    /// Whether the connection is open and answers a ping. Without a pong within 5 seconds it is lost.
    func check() async -> Bool {
        guard state == .open, let current else { return false }
        let check = pendingCheck ?? startCheck(of: current)
        pendingCheck = check
        return await check.result.value
    }

    private func startCheck(of attempt: Attempt) -> Check {
        let answer = FirstResult()
        let ping = Task {
            do {
                try await attempt.transport.ping()
                answer.set(.success(()))
            } catch {
                // Not an answer. If the connection has ended, its stream says why; if not, the time runs out.
                Self.log.notice("Ping failed \(Log.kind(of: error), privacy: .public)")
            }
        }
        let limit = Task {
            if await waited(Self.pongLimit) { answer.set(.failure(URLError(.timedOut))) }
        }
        let result = Task {
            let isAnswered = await answer.isSuccess()
            ping.cancel()
            limit.cancel()
            guard isCurrent(attempt) else { return false }
            pendingCheck = nil
            if !isAnswered { lost(attempt, as: .lost) }
            return isAnswered
        }
        return Check(answer: answer, result: result)
    }

    // MARK: - Waiting

    private func startAwayTimer() {
        awayTimer = Task {
            guard await waited(Self.longAway) else { return }
            hasBeenAwayLong = true
        }
    }

    private func endAway() {
        awayTimer?.cancel()
        hasBeenAwayLong = false
    }

    /// Whether the time passed, rather than the wait being cancelled.
    private func waited(_ duration: Duration) async -> Bool {
        do {
            try await clock.sleep(for: duration)
        } catch {
            return false
        }
        return !Task.isCancelled
    }
}

private extension FirstResult {
    func isSuccess() async -> Bool {
        do {
            try await withCheckedThrowingContinuation { deliver(to: $0) }
            return true
        } catch {
            return false
        }
    }
}
