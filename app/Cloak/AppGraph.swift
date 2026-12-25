import Foundation
import GRDB
import LibSignalClient
import OSLog
import UIKit

/// The encrypted database and the stores over it, opened together: any one failing means there is no usable storage.
struct LocalStore {
    let database: DatabaseQueue
    let messages: GRDBMessageRepository
    let backlogCursor: GRDBBacklogCursor
    let registration: GRDBRegistrationState
    let owners: GRDBDeviceOwnerStore

    init(database: DatabaseQueue) throws {
        self.database = database
        messages = try GRDBMessageRepository(database: database)
        backlogCursor = try GRDBBacklogCursor(database: database)
        registration = try GRDBRegistrationState(database: database)
        owners = try GRDBDeviceOwnerStore(database: database)
    }
}

/// What the conversation screens need for one signed-in user.
struct MessagingGraph {
    let lookup: any UserLookupClient
    /// They finish sending after their chat is left, so they are kept here rather than by a screen.
    let connections: ChatConnections
    let crypto: any MessageCrypting
    let keyChangeLog: any KeyChangeReading
    let backlogSync: any BacklogSyncing
    let mySub: String
}

/// The running app's objects, built once (keel-ios:architecture). It outlives the scene and its views, because two
/// sessions, or a second restore, would use a single-use renewal token twice.
@MainActor
final class AppGraph {
    private static let log = Log.logger(category: "app")

    let auth: any AuthService
    let session: SignInSession
    let model: SessionModel
    let sceneCover: SceneCover
    let registration: DeviceRegistrationService
    var messages: any MessageRepository { store.messages }
    /// Built when key setup finishes, and kept with the model's `ready` stage.
    private(set) var messaging: MessagingGraph?

    private let store: LocalStore
    private let baseURL: URL
    private let websocketURL: URL
    private let background = UIKitBackgroundTime(application: .shared)

    init(config: AppConfig, websocketURL: URL, store: LocalStore) {
        self.store = store
        self.websocketURL = websocketURL
        baseURL = config.apiBaseURL
        auth = KeycloakAuthService(issuer: config.oidcIssuer, clientId: config.oidcClientID)
        let authenticator = LocalDeviceAuthenticator()
        let service = KeycloakTokenClient(
            issuer: config.oidcIssuer, clientId: config.oidcClientID,
            runner: URLSessionHTTPFormRunner(), now: { Date() })
        let saved = KeychainSignInStore()
        session = SignInSession(
            service: service, store: saved, background: background,
            canSave: { await authenticator.hasPasscode }, now: { Date() })
        let lock = AppLock(authenticator: authenticator)
        model = SessionModel(
            session: session, service: service, store: saved, owners: store.owners,
            lock: lock, authenticator: authenticator)
        sceneCover = SceneCover(model: model, lock: lock, notifications: .default) { CoverWindowPresenter(scene: $0) }
        registration = DeviceRegistrationService(
            publisher: HTTPDeviceKeyPublisher(baseURL: baseURL, runner: URLSessionHTTPRunner()),
            vault: GRDBDeviceKeyVault(database: store.database),
            state: store.registration,
            oneTimeCount: 100)
    }

    /// Not tied to a view, whose tasks end with its scene.
    func start() {
        Task { [model] in await model.observeEndings() }
        Task { [model] in await model.launch() }
    }

    /// Reloads the key store that setup persisted and builds the messaging graph on it, or shows the key error.
    func finishSetup(sub: String) {
        var completion = SetupCompletion.resolve(database: store.database)
        if case let .ready(keys) = completion {
            do {
                messaging = try makeMessaging(keys: keys, sub: sub)
            } catch {
                Self.log.error("Messaging setup failed \(Log.kind(of: error), privacy: .public)")
                completion = .keysUnavailable
            }
        }
        model.setupFinished(completion)
    }

    private func makeMessaging(keys: SignalKeyStore, sub: String) throws -> MessagingGraph {
        let address = try ProtocolAddress(name: sub, deviceId: 1)
        let crypto = MessageCrypto(store: keys, localAddress: address)
        return MessagingGraph(
            lookup: HTTPUserLookupClient(baseURL: baseURL, runner: URLSessionHTTPGetRunner()),
            connections: ChatConnections(
                services: ChatConnection.Services(
                    mySub: sub, myDeviceId: 1, repository: store.messages,
                    bundleClient: HTTPPreKeyBundleClient(baseURL: baseURL, runner: URLSessionHTTPGetRunner()),
                    establisher: SessionEstablisher(store: keys, localAddress: address),
                    crypto: crypto, tokens: session, background: background),
                clock: ContinuousClock(),  // goes on while the app is suspended
                makeTransport: { [websocketURL] in WebSocketMessageTransport(url: websocketURL) }),
            crypto: crypto,
            keyChangeLog: keys,
            backlogSync: BacklogSync(
                client: HTTPMessageHistoryClient(baseURL: baseURL, runner: URLSessionHTTPGetRunner()),
                crypto: crypto, repository: store.messages, cursor: store.backlogCursor, mySub: sub, tokens: session),
            mySub: sub)
    }
}
