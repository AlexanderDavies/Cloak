import Foundation
@testable import Cloak

/// A connection over scripted transports, one for each attempt, whose reports are counted so that a test can wait for
/// them.
///
/// Sleeps begin in a fixed number, which tests wait for before moving the clock: one on starting (away for long), one
/// on opening (the next ping), two on a loss (away for long, the next attempt), one on a failed attempt (the next) and
/// one for each check (its limit). A connection lost by its own ping begins one more, for the next ping, which ends at
/// once.
@MainActor
final class ServerConnectionScenario {
    let clock = ManualClock()
    let network = FakeNetworkReturn()
    let connection: ServerConnection
    /// Each transport made, so each attempt.
    var made: EventCount { line.made }
    let opened = EventCount()
    let lost = EventCount()
    let handling = EventCount()
    private(set) var losses: [ConnectionLoss] = []
    /// The ids of the messages handed over, in order, when their handling began.
    private(set) var handled: [String] = []
    /// Whether each held handling had been cancelled when it went on.
    private(set) var cancellations: [Bool] = []
    /// Handling a message waits for ``finishHandling()``.
    var holdsHandling = false
    private var held: CheckedContinuation<Void, Never>?
    private let line: TransportLine

    /// - Parameter transports: for the first attempts; later ones get a transport that accepts everything.
    init(_ transports: [ScriptedTransport] = [], tokens: any AccessTokens = FakeAccessTokens()) {
        let line = TransportLine(transports)
        self.line = line
        connection = ServerConnection(
            makeTransport: { line.next() }, tokens: tokens, network: network, clock: clock,
            backoff: Backoff(jitter: { 1 }))
        connection.onOpen = { [weak self] in self?.opened.record() }
        connection.onLoss = { [weak self] loss in
            self?.losses.append(loss)
            self?.lost.record()
        }
        connection.onFrame = { [weak self] in await self?.handle($0) }
    }

    /// The transport of the attempt with this number, from 0.
    func transport(_ number: Int) -> ScriptedTransport { line.used[number] }

    /// Starts and waits until it is open and the next ping is due. Two sleeps have begun.
    func open() async {
        connection.start()
        await opened.wait(for: 1)
        await clock.sleeps.wait(for: 2)
    }

    /// Checks that the next attempt comes after `delay` and no sooner, and waits until its transport is made.
    func expectAttempt(after delay: Duration) async -> Bool {
        let (asleep, attempts) = (clock.sleeping, made.count)
        clock.advance(by: delay - .milliseconds(1))
        let waited = clock.sleeping == asleep && made.count == attempts
        clock.advance(by: .milliseconds(1))
        await made.wait(for: attempts + 1)
        return waited
    }

    func finishHandling() {
        held?.resume()
        held = nil
    }

    private func handle(_ frame: InboundFrame) async {
        guard case let .message(envelope) = frame else { return }
        handled.append(envelope.messageId)
        if holdsHandling {
            await withCheckedContinuation { continuation in
                held = continuation
                handling.record()
            }
            cancellations.append(Task.isCancelled)
        } else {
            handling.record()
        }
    }

    static func message(_ id: String) -> MessageEnvelope {
        MessageEnvelope(
            messageId: id, toSub: "alice", toDeviceId: 1, fromDeviceId: 1, messageType: .normal, conversationId: "c",
            ciphertext: "", fromSub: "bob")
    }
}

/// Gives each attempt a transport of its own.
@MainActor
final class TransportLine {
    let made = EventCount()
    private(set) var used: [ScriptedTransport] = []
    private var waiting: [ScriptedTransport]
    private let makeLater: () -> ScriptedTransport

    /// - Parameter makeLater: makes the ones after `transports`, by default ones that accept everything.
    init(_ transports: [ScriptedTransport] = [],
         then makeLater: @escaping () -> ScriptedTransport = { ScriptedTransport() }) {
        waiting = transports
        self.makeLater = makeLater
    }

    func next() -> ScriptedTransport {
        let transport = waiting.isEmpty ? makeLater() : waiting.removeFirst()
        used.append(transport)
        made.record()
        return transport
    }
}
