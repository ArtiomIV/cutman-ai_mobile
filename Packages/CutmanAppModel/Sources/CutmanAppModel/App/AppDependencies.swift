import CryptoKit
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
    /// One `DELETE /me` attempt for an unpairing the regia has not
    /// confirmed (PROTOCOL.md § 11): finds the regia (the given addresses
    /// first, then the kept ones, the kept pin), opens a session with the
    /// OLD key, held in memory only (never a store: a new pairing's token is
    /// never touched), and calls. Never throws: the result says what
    /// happened (`UnpairOutcome` reads it).
    public var unpairAtRegia: @Sendable (PendingUnpair, [MobileEndpoint]) async -> Result<Unpaired, MobileAPIError>
    public var now: @Sendable () -> Date
    /// Joins the regia's hotspot (T16.22). The app without the Hotspot
    /// Configuration capability: never joins, the user does it by hand.
    public var hotspot: any HotspotJoining
    /// «Copia password» for the hotspot.
    public var pasteboard: any PasswordPasteboard
    /// What the camera recorded (T16.18); nothing by default.
    public var camera: any CameraRecordings = NoCameraRecordings()
    /// Stops the parts on their way while the phone is hot. It must be the
    /// one that wraps the transports `makeRuntime` uses (`live` does it).
    public var sendingPause = SendingPause()

    public init(
        secrets: any SecretStore, store: TransferStore, staging: StagingArea, videos: any VideoSource,
        preferences: AppPreferences, makePairingService: @escaping @Sendable () throws -> any PairingService,
        makeRuntime: @escaping @Sendable (PairingRecord) throws -> PairedRuntime,
        probeHosts: @escaping @Sendable (PairingRecord) async -> String? = { _ in nil },
        unpairAtRegia: @escaping @Sendable (PendingUnpair, [MobileEndpoint]) async -> Result<Unpaired, MobileAPIError> =
            { _, _ in .failure(.transport(.cannotConnectToHost)) },
        now: @escaping @Sendable () -> Date = Date.init,
        hotspot: any HotspotJoining = ManualHotspotJoining(),
        pasteboard: any PasswordPasteboard = NoPasteboard()
    ) {
        self.secrets = secrets
        self.store = store
        self.staging = staging
        self.videos = videos
        self.preferences = preferences
        self.makePairingService = makePairingService
        self.makeRuntime = makeRuntime
        self.probeHosts = probeHosts
        self.unpairAtRegia = unpairAtRegia
        self.now = now
        self.hotspot = hotspot
        self.pasteboard = pasteboard
    }

    /// The live app: secrets in `secrets` (the Keychain), the device key from
    /// `DeviceKeyStore` (the Secure Enclave), the pinned regia, and the parts'
    /// transport `makeTransport` makes for an address and its pin (the app:
    /// the background session, T16.13; by default the foreground one).
    public static func live(
        secrets: any SecretStore, store: TransferStore, staging: StagingArea, videos: any VideoSource,
        preferences: AppPreferences, device: DeviceDescription, sendingPause: SendingPause = SendingPause(),
        makeTransport: @escaping @Sendable (MobileEndpoint, String) -> any PartTransport = {
            ForegroundPartTransport(endpoint: $0, pin: $1)
        }
    ) -> AppDependencies {
        var deps = AppDependencies(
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
                    transport: sendingPause.wrap(makeTransport(endpoint, record.spkiPin)), staging: staging,
                    tokens: UploadTokenVault(store: secrets))
                return PairedRuntime(regia: session, engine: CoordinatorEngine(coordinator: coordinator))
            },
            probeHosts: { record in
                let endpoints = record.hosts.compactMap { MobileEndpoint(host: $0, port: record.port) }
                let found = await RegiaProbe.first(endpoints) { MobileAPIClient(endpoint: $0, pin: record.spkiPin) }
                return try? found.get().host
            },
            unpairAtRegia: { pending, extra in
                await liveUnpair(pending, firstTrying: extra)
            })
        deps.sendingPause = sendingPause
        return deps
    }

    /// The live `unpairAtRegia`: every address at once (`RegiaProbe`), then
    /// a session of the old key, in memory only, and `DELETE /me`.
    static func liveUnpair(_ pending: PendingUnpair, firstTrying extra: [MobileEndpoint]) async
        -> Result<Unpaired, MobileAPIError>
    {
        let pin = pending.spkiPin
        let endpoint: MobileEndpoint
        switch await RegiaProbe.first(pending.endpoints(firstTrying: extra), client: {
            MobileAPIClient(endpoint: $0, pin: pin)
        }) {
        case .success(let found): endpoint = found
        // Another key at the regia's addresses: it regenerated its identity (§ 1).
        case .failure(.identityMismatch): return .failure(.serverIdentityMismatch)
        case .failure: return .failure(.transport(.cannotConnectToHost))
        }
        let key: any DeviceKey
        do {
            key = try pending.deviceKey()
        } catch {
            return .failure(.invalidArgument("device key"))
        }
        let session = SessionClient(
            api: MobileAPIClient(endpoint: endpoint, pin: pin), deviceID: pending.deviceID, key: key, store: nil)
        let result: Result<Unpaired, MobileAPIError>
        do {
            result = .success(try await session.unpair())
        } catch {
            result = .failure(error)
        }
        await session.close()
        return result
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
/// A device key «Scollega» could not delete (PROTOCOL.md § 11.2): deleted
/// before the next pairing makes its key, or that pairing is refused.
enum RetiredDeviceKey: Error {
    case stillStored

    static func fingerprint(_ blob: Data) -> String {
        SHA256.hash(data: blob).map { String(format: "%02x", $0) }.joined()
    }

    /// Recorded when the key could be neither read nor deleted: whatever
    /// key is stored at the next pairing is that one (none is made while a
    /// key is retired).
    static let unknown = "unknown"  // not translated: it is kept in the Keychain

    /// Deletes the retired key if it is still the stored one. Throws
    /// `stillStored` when it may still be there: not deleted, or the
    /// store cannot even be read (never reused on a guess).
    static func deleteIfStill(in secrets: any SecretStore, preferences: AppPreferences) throws {
        guard let retired = preferences.retiredDeviceKey else { return }
        let blob: Data?
        do {
            blob = try DeviceKeyStore.storedBlob(in: secrets)
        } catch {
            throw RetiredDeviceKey.stillStored
        }
        if let blob, retired == unknown || fingerprint(blob) == retired {
            do {
                try DeviceKeyStore.delete(from: secrets)
            } catch {
                throw RetiredDeviceKey.stillStored
            }
        }
        preferences.retiredDeviceKey = nil
    }
}

final class LazyPairingService: PairingService, @unchecked Sendable {
    // @unchecked: `current` is touched only under `lock`.
    private let lock = NSLock()
    private let make: @Sendable () throws -> any PairingService
    /// The service of the latest `start`, for its status polls.
    private var current: (any PairingService)?

    init(make: @escaping @Sendable () throws -> any PairingService) {
        self.make = make
    }

    func start(_ invite: PairingInvite) async -> Result<PairingRequestSent, PairingFailure> {
        let made: Result<any PairingService, PairingFailure> = lock.withLock {
            do {
                let service = try make()
                current = service
                return .success(service)
            } catch RetiredDeviceKey.stillStored {
                current = nil
                return .failure(.oldKeyKept)
            } catch {
                current = nil
                return .failure(.keyUnavailable)
            }
        }
        switch made {
        case .success(let service): return await service.start(invite)
        case .failure(let failure): return .failure(failure)
        }
    }

    func status(of request: PairingRequestSent, pin: String) async throws -> PairingStatusOut {
        guard let service = lock.withLock({ current }) else {
            throw MobileAPIError.invalidArgument("no pairing service")
        }
        return try await service.status(of: request, pin: pin)
    }
}
