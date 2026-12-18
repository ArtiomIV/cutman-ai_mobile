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
    /// The pairing service, made when first needed (it creates the device
    /// key in the Secure Enclave).
    public var makePairingService: @Sendable () throws -> any PairingService
    /// The session and the queue for a paired regia.
    public var makeRuntime: @Sendable (PairingRecord) throws -> PairedRuntime
    public var now: @Sendable () -> Date

    public init(
        secrets: any SecretStore, store: TransferStore, staging: StagingArea, videos: any VideoSource,
        preferences: AppPreferences, makePairingService: @escaping @Sendable () throws -> any PairingService,
        makeRuntime: @escaping @Sendable (PairingRecord) throws -> PairedRuntime,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.secrets = secrets
        self.store = store
        self.staging = staging
        self.videos = videos
        self.preferences = preferences
        self.makePairingService = makePairingService
        self.makeRuntime = makeRuntime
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
                let key = try DeviceKeyStore.loadOrCreate(in: secrets)
                let api = MobileAPIClient(endpoint: endpoint, pin: record.spkiPin)
                let session = SessionClient(api: api, deviceID: record.deviceID, key: key, store: secrets)
                let coordinator = TransferCoordinator(
                    store: store, server: session,
                    transport: ForegroundPartTransport(endpoint: endpoint, pin: record.spkiPin), staging: staging,
                    tokens: UploadTokenVault(store: secrets))
                return PairedRuntime(
                    regia: session, engine: CoordinatorEngine(coordinator: coordinator),
                    forgetSession: { await session.forgetSession() })
            })
    }

    public enum RuntimeError: Error, Sendable {
        /// The saved pairing has no usable address.
        case noAddress
    }
}

/// Makes the pairing service when the first QR is read, so the app never
/// creates a device key before it is needed.
///
/// A class with a lock, not an actor: an actor method with typed throws that
/// awaits another typed-throws call through an existential crashed the
/// Swift 6.2 runtime («freed pointer was not the last allocation»).
final class LazyPairingService: PairingService, @unchecked Sendable {
    // @unchecked: `made` is touched only under `lock`.
    private let lock = NSLock()
    private let make: @Sendable () throws -> any PairingService
    private var made: (any PairingService)?

    init(make: @escaping @Sendable () throws -> any PairingService) {
        self.make = make
    }

    /// The service, made once; `nil` when it cannot be made (no device key).
    private func resolve() -> (any PairingService)? {
        lock.withLock {
            if let made { return made }
            made = try? make()
            return made
        }
    }

    func start(_ invite: PairingInvite) async throws -> PairingRequestSent {
        guard let service = resolve() else { throw PairingFailure.keyUnavailable }
        return try await service.start(invite)
    }

    func status(of request: PairingRequestSent, pin: String) async throws -> PairingStatusOut {
        guard let service = resolve() else { throw MobileAPIError.invalidArgument("no pairing service") }
        return try await service.status(of: request, pin: pin)
    }
}
