import CutmanProtocol
import CutmanTransfer
import Foundation

/// What `AppModel` is built from: the live app's (Keychain, SwiftData on
/// disk, PhotoKit, the regia over the network) or a fixture's (memory only).
public struct AppDependencies: Sendable {
    public var secrets: any SecretStore
    public var store: TransferStore
    public var staging: StagingArea
    public var videos: any VideoSource
    public var preferences: AppPreferences
    /// A pairing service, made anew for every scanned QR: it reads the device
    /// key from `secrets` then (creating it in the Secure Enclave when there
    /// is none), so pairing and the session always use the same key.
    public var makePairingService: @Sendable () throws -> any PairingService
    /// The session and the queue for a paired regia. Never creates a device
    /// key: a missing one throws `DeviceKeyError.missing` (pair again).
    public var makeRuntime: @Sendable (PairingRecord) throws -> PairedRuntime
    /// Asks every saved address of the paired regia at once; the first that
    /// answers as that regia (its pin), or `nil`.
    public var probeHosts: @Sendable (PairingRecord) async -> String?
    public var now: @Sendable () -> Date

    public init(
        secrets: any SecretStore, store: TransferStore, staging: StagingArea, videos: any VideoSource,
        preferences: AppPreferences, makePairingService: @escaping @Sendable () throws -> any PairingService,
        makeRuntime: @escaping @Sendable (PairingRecord) throws -> PairedRuntime,
        probeHosts: @escaping @Sendable (PairingRecord) async -> String? = { _ in nil },
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.secrets = secrets
        self.store = store
        self.staging = staging
        self.videos = videos
        self.preferences = preferences
        self.makePairingService = makePairingService
        self.makeRuntime = makeRuntime
        self.probeHosts = probeHosts
        self.now = now
    }

    /// The live app: secrets in `secrets` (the Keychain), the device key from
    /// `DeviceKeyStore` (the Secure Enclave), the pinned regia, the
    /// foreground transport («modalità serata»; the background one waits for
    /// M0 on a real iPhone).
    public static func live(
        secrets: any SecretStore, store: TransferStore, staging: StagingArea, videos: any VideoSource,
        preferences: AppPreferences, device: DeviceDescription
    ) -> AppDependencies {
        AppDependencies(
            secrets: secrets, store: store, staging: staging, videos: videos, preferences: preferences,
            makePairingService: {
                LivePairingService(key: try DeviceKeyStore.loadOrCreate(in: secrets), device: device)
            },
            makeRuntime: { record in
                guard let endpoint = record.endpoint else { throw RuntimeError.noAddress }
                let key = try DeviceKeyStore.load(from: secrets)
                let api = MobileAPIClient(endpoint: endpoint, pin: record.spkiPin)
                let session = SessionClient(
                    api: api, deviceID: record.deviceID, key: key, store: secrets, tokenKey: record.sessionTokenKey)
                let coordinator = TransferCoordinator(
                    store: store, server: session,
                    transport: ForegroundPartTransport(endpoint: endpoint, pin: record.spkiPin), staging: staging,
                    tokens: UploadTokenVault(store: secrets))
                return PairedRuntime(regia: session, engine: CoordinatorEngine(coordinator: coordinator))
            },
            probeHosts: { record in
                let endpoints = record.hosts.compactMap { MobileEndpoint(host: $0, port: record.port) }
                let found = await RegiaProbe.first(endpoints) { MobileAPIClient(endpoint: $0, pin: record.spkiPin) }
                return try? found.get().host
            })
    }

    public enum RuntimeError: Error, Sendable {
        /// The saved pairing has no usable address.
        case noAddress
    }
}

/// Makes a pairing service for each scanned QR, so the app never creates a
/// device key before it is needed, and a key deleted by «Scollega» is never
/// reused by a service made before it.
///
/// A class with a lock, not an actor: an actor method with typed throws that
/// awaits another typed-throws call through an existential crashed the
/// Swift 6.2 runtime («freed pointer was not the last allocation»).
final class LazyPairingService: PairingService, @unchecked Sendable {
    // @unchecked: `current` is touched only under `lock`.
    private let lock = NSLock()
    private let make: @Sendable () throws -> any PairingService
    /// The service of the latest `start`, for its status polls.
    private var current: (any PairingService)?

    init(make: @escaping @Sendable () throws -> any PairingService) {
        self.make = make
    }

    func start(_ invite: PairingInvite) async throws -> PairingRequestSent {
        let service: (any PairingService)? = lock.withLock {
            current = try? make()
            return current
        }
        guard let service else { throw PairingFailure.keyUnavailable }
        return try await service.start(invite)
    }

    func status(of request: PairingRequestSent, pin: String) async throws -> PairingStatusOut {
        guard let service = lock.withLock({ current }) else {
            throw MobileAPIError.invalidArgument("no pairing service")
        }
        return try await service.status(of: request, pin: pin)
    }
}
