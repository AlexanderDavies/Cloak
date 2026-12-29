import Foundation
import os
@testable import Cloak

/// A contact whose keys never changed.
struct NoKeyChanges: KeyChangeReading {
    func changes(peerSub: String) throws -> [KeyChange] { [] }
}

/// Lets everything already queued on the main actor run.
@MainActor
func settle() async { await Task {}.value }

/// Counts the runs that started and ended.
@MainActor
final class WatchedBackgroundTime: BackgroundTime {
    let started = EventCount()
    let ended = EventCount()

    nonisolated func run<T: Sendable>(_ work: @Sendable () async throws -> T) async throws -> T {
        await started.record()
        let value = try await work()
        await ended.record()
        return value
    }
}

/// Gives out "old", and holds its renewal to "new" until ``release()``.
@MainActor
final class HeldRenewal: AccessTokens {
    let renewals = EventCount()
    let renewed = EventCount()
    private var held: CheckedContinuation<Void, Never>?

    func token() async throws -> String { "old" }

    func token(replacing refused: String) async throws -> String {
        await withCheckedContinuation { continuation in
            held = continuation
            renewals.record()
        }
        renewed.record()
        return "new"
    }

    func release() {
        held?.resume()
        held = nil
    }
}

/// Counts the sessions set up. `exists` says whether there is one from the start.
final class CountingSessions: SessionEstablishing {
    private let exists: Bool
    private let count = OSAllocatedUnfairLock(initialState: 0)

    init(exists: Bool) { self.exists = exists }

    var established: Int { count.withLock { $0 } }

    func establishOutbound(with bundle: RemotePreKeyBundle, recipientSub: String) throws {
        count.withLock { $0 += 1 }
    }
    func replaceSession(with bundle: RemotePreKeyBundle, recipientSub: String) throws {}
    func storedKey(recipientSub: String, deviceId: UInt32) throws -> Data? { nil }
    func hasSession(recipientSub: String, deviceId: UInt32) -> Bool { exists || established > 0 }
}

/// Leaves the content readable and makes each message for the next of `keys`.
final class KeyedCrypto: MessageCrypting {
    private let state: OSAllocatedUnfairLock<[Data]>

    init(_ keys: [Data] = []) { state = OSAllocatedUnfairLock(initialState: keys) }

    func encrypt(_ plaintext: Data, to recipientSub: String, deviceId: UInt32) throws -> EncryptedPayload {
        let key = state.withLock { $0.isEmpty ? Data(count: 33) : $0.removeFirst() }
        return EncryptedPayload(ciphertext: plaintext, type: .normal, recipientIdentityKey: key)
    }
}
