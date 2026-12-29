import Foundation
import GRDB
import LibSignalClient
import OSLog
import UIKit

/// The encrypted database and the stores over it, opened together: any one failing means there is no usable storage.
struct LocalStore {
    let database: DatabaseQueue
    /// Also the outgoing queue.
    let messages: GRDBMessageRepository
    let confirmations: GRDBConfirmationStore
    let unopened: GRDBUnopenedMessageStore
    let expiry: GRDBExpiryStore
    let backlogCursor: GRDBBacklogCursor
    let registration: GRDBRegistrationState
    let owners: GRDBDeviceOwnerStore

    init(database: DatabaseQueue) throws {
        self.database = database
        messages = try GRDBMessageRepository(database: database)
        confirmations = GRDBConfirmationStore(database: database)
        unopened = GRDBUnopenedMessageStore(database: database)
        expiry = GRDBExpiryStore(database: database)
        backlogCursor = try GRDBBacklogCursor(database: database)
        registration = try GRDBRegistrationState(database: database)
        owners = try GRDBDeviceOwnerStore(database: database)
    }

    /// Opens what is stored at `location`. No key there means a sign-out that was cut short, or a new install, so `web`
    /// is emptied before anything can use the network.
    static func open(in location: DatabaseLocation, web: WebTraces) throws -> LocalStore {
        try LocalStore(database: EncryptedDatabase.open(in: location, whenKeyIsMissing: web.empty))
    }
}

/// What the conversation screens need for one signed-in user.
struct MessagingGraph {
    let lookup: any UserLookupClient
    /// They finish sending after their chat is left, so they are kept here rather than by a screen.
    let connections: ChatConnections
    /// The one way in for messages, for the open chat and the backlog sync.
    let receiver: any MessageReceiving
    let keyChangeLog: any KeyChangeReading
    let backlogSync: any BacklogSyncing
    let mySub: String
}

/// What a graph takes from outside the app: Keycloak, the Keychain, Face ID, the server and the data on this iPhone.
struct AppEdges {
    let tokenService: any TokenService
    let signIns: any SignInStore
    let authenticator: any DeviceAuthenticator
    let publisher: any DeviceKeyPublisher
    let data: any LocalDataErasing
}

/// The running app's objects (keel-ios:architecture), for as long as nobody signs out: ``AppStartup`` then replaces
/// them all. They outlive the scene and its views, because two sessions, or a second restore, would use a single-use
/// renewal token twice.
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

    let store: LocalStore
    private let baseURL: URL
    private let websocketURL: URL
    private let background = UIKitBackgroundTime(application: .shared)
    private let data: any LocalDataErasing
    private let onSignedOut: @MainActor () -> Void
    private lazy var signingOut = SignOut(
        data: data, session: session, endConnections: { [weak self] in self?.messaging?.connections.endAll() })

    /// - Parameter onSignedOut: called once, when the user has signed out and this graph is of no more use.
    init(config: AppConfig, websocketURL: URL, store: LocalStore, edges: AppEdges,
         onSignedOut: @escaping @MainActor () -> Void) {
        self.store = store
        self.websocketURL = websocketURL
        self.onSignedOut = onSignedOut
        data = edges.data
        baseURL = config.apiBaseURL
        auth = KeycloakAuthService(issuer: config.oidcIssuer, clientId: config.oidcClientID)
        let authenticator = edges.authenticator
        session = SignInSession(
            service: edges.tokenService, store: edges.signIns, background: background,
            canSave: { await authenticator.hasPasscode }, now: { Date() })
        let lock = AppLock(authenticator: authenticator)
        model = SessionModel(
            session: session, service: edges.tokenService, store: edges.signIns, owners: store.owners,
            lock: lock, authenticator: authenticator)
        sceneCover = SceneCover(model: model, lock: lock, notifications: .default) { CoverWindowPresenter(scene: $0) }
        registration = DeviceRegistrationService(
            publisher: edges.publisher,
            vault: GRDBDeviceKeyVault(database: store.database),
            state: store.registration,
            oneTimeCount: 100)
    }

    /// Not tied to a view, whose tasks end with its scene.
    func start() {
        Task { [model] in await model.observeEndings() }
        Task { [model] in await model.launch() }
    }

    /// Deletes everything stored on this iPhone and ends this sign-in. Throws only when nothing could be deleted; the
    /// user is then still signed in. Calling it again after a sign-out, or during one, does nothing.
    func signOut() async throws {
        if try await signingOut.run() { onSignedOut() }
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
        let receiver = MessageReceiver(crypto: crypto, mySub: sub)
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
            receiver: receiver,
            keyChangeLog: keys,
            backlogSync: BacklogSync(
                client: HTTPMessageHistoryClient(baseURL: baseURL, runner: URLSessionHTTPGetRunner()),
                receiver: receiver, cursor: store.backlogCursor, confirmations: store.confirmations,
                expiry: store.expiry, tokens: session),
            mySub: sub)
    }
}
