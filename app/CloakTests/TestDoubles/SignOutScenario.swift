import Foundation
import GRDB
import os
import Testing
@testable import Cloak

/// The app from its launch on, over a real encrypted database file and its real Keychain key, in a place of its own.
/// Keycloak, the saved sign-in, Face ID and the server are fakes. Call ``cleanUp()`` when done.
@MainActor
final class SignOutScenario {
    let location: DatabaseLocation
    let service: FakeTokenService
    let signIns = FakeSignInStore()
    let web: WebTraces
    private let refusesKeyDeletion = OSAllocatedUnfairLock(initialState: false)
    private let config: AppConfig
    /// Each connection attempt gets one of its own, which reaches nobody.
    let line = TransportLine { ScriptedTransport(holdsFirst: true) }
    private(set) var startup: AppStartup
    /// Ends one graph built so far and closes its database. A graph's own tasks would keep it open after the test.
    private var endings: [() -> Void] = []

    init(end: Result<Void, RenewalError> = .success(())) throws {
        location = DatabaseLocation(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("cloak-sign-out-\(UUID().uuidString)", isDirectory: true),
            keyAccount: "cloak.test.\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: location.directory, withIntermediateDirectories: true)
        service = FakeTokenService(end: end)
        web = try .separate()
        config = AppConfig(
            apiBaseURL: try #require(URL(string: "https://api.example.com")),
            oidcIssuer: try #require(URL(string: "https://id.example.com/realms/cloak")), oidcClientID: "cloak-ios")
        startup = AppStartup { _ in .failure(.storage) }
        relaunch()
    }

    func cleanUp() {
        endings.forEach { $0() }
        endings = []
        try? KeychainSecret.delete(account: location.keyAccount)
        try? FileManager.default.removeItem(at: location.directory)
    }

    /// Starts the app again on what is stored.
    func relaunch() {
        startup = AppStartup { [weak self] in self?.build(onSignedOut: $0) ?? .failure(.storage) }
    }

    private func build(onSignedOut: @escaping @MainActor () -> Void) -> AppStartup.Outcome {
        do {
            let store = try LocalStore.open(in: location, web: web)
            let eraser = LocalDataEraser(database: store.database, location: location, web: web)
            let graph = AppGraph(
                config: config, store: store,
                edges: AppEdges(
                    tokenService: service, signIns: signIns, authenticator: FakeDeviceAuthenticator(),
                    publisher: AcceptingPublisher(),
                    makeTransport: { [line] in line.next() },
                    data: FailingKeyEraser(wrapped: eraser, refuses: refusesKeyDeletion)),
                onSignedOut: onSignedOut)
            endings.append { [weak graph] in
                graph?.messaging?.messaging.end()
                try? store.database.close()
            }
            return .success(graph)
        } catch {
            return .failure(.storage)
        }
    }

    func refuseKeyDeletion(_ refuses: Bool) { refusesKeyDeletion.withLock { $0 = refuses } }

    var graph: AppGraph {
        get throws {
            guard case let .success(graph) = startup.outcome else { throw NotStarted() }
            return graph
        }
    }

    /// The running graph, once it has read the saved sign-in and shows the sign-in screen.
    func graphShowingSignIn() async throws -> AppGraph {
        let graph = try graph
        await waitUntil { graph.model.showsSignIn }
        return graph
    }

    /// Signs `sub` in on the sign-in screen and finishes key setup.
    func signIn(_ sub: String) async throws {
        let graph = try await graphShowingSignIn()
        // The graph runs on the real time, so the token must not expire in any year this runs.
        await graph.model.signedIn(.fake(sub: sub, expiresIn: 3_000_000_000))
        try await graph.registration.ensureRegistered(tokens: graph.session)
        graph.finishSetup(sub: sub)
        try #require(graph.model.stage == .ready(sub: sub))
    }

    func saveMessage(_ text: String = "a secret", id: String = "m1") throws {
        try graph.messages.save(.fromCarol(text, id: id))
    }

    func identityKey() throws -> Data {
        let stored = try SignalKeyStore.loadLocalIdentity(try graph.store.database)
        return try #require(stored).0.identityKey.serialize()
    }

    func databaseKey() throws -> String? { try KeychainSecret.load(account: location.keyAccount) }

    struct NotStarted: Error {}
}

extension StoredMessage {
    static func fromCarol(_ text: String, id: String) -> StoredMessage {
        StoredMessage(
            messageId: id, conversationId: "conversation", peerSub: "carol", isMine: false,
            sentAt: Date(timeIntervalSince1970: 10), body: text, status: .sent)
    }
}

private struct AcceptingPublisher: DeviceKeyPublisher {
    func publish(_ bundle: PublicKeyBundle, accessToken: String) async throws {}
}

/// Refuses to delete the key while told to, as the Keychain can.
private struct FailingKeyEraser: LocalDataErasing {
    let wrapped: any LocalDataErasing
    let refuses: OSAllocatedUnfairLock<Bool>

    func deleteKey() throws {
        guard !refuses.withLock({ $0 }) else {
            throw KeychainSecret.KeychainError.status(errSecInteractionNotAllowed)
        }
        try wrapped.deleteKey()
    }

    func deleteData() throws { try wrapped.deleteData() }
}
