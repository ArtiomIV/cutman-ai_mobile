import CryptoKit
import CutmanProtocol
import Foundation

/// An unpairing the regia has not confirmed yet (PROTOCOL.md § 11, step 2):
/// what «Scollega» keeps, apart from everything else, ONLY to call
/// `DELETE /me` later. The old device key is in it (opaque, as
/// `DeviceKeyStore` keeps it): it only signs that retry's challenge and is
/// never used to pair again. Lives in the Keychain, never in SwiftData or
/// UserDefaults.
public struct PendingUnpair: Codable, Sendable, Hashable {
    public var deviceID: String
    public var hosts: [String]
    public var port: Int
    public var spkiPin: String
    public var regiaName: String
    /// When «Scollega» was pressed.
    public var since: Date
    /// Failed attempts so far (picks the next pause).
    public var attempts: Int
    /// No automatic attempt before this (launch, foreground and a Wi-Fi
    /// change try anyway, at most once per `eventSpacing`).
    public var nextAttemptAt: Date
    /// When it was last tried (any way); `nil` before the first try.
    public var lastAttemptAt: Date?
    /// The old key, `DeviceKeyStore.storedBlob` format.
    var keyBlob: Data
    /// The networks iOS keeps for that regia's hotspot (names only: the
    /// passwords are gone from the app). Removed from iOS once the regia is
    /// told or given up: on a hotspot evening `DELETE /me` travels on that
    /// network. At most `hotspotKeptFor` after «Scollega», though: then iOS
    /// forgets them even if the regia is still to be told (the retry goes
    /// on over whatever network the phone is on). `nil` in records written
    /// before.
    public var hotspotSSIDs: [String]?

    public init(record: PairingRecord, keyBlob: Data, since: Date, hotspotSSIDs: [String] = []) {
        deviceID = record.deviceID
        hosts = record.hosts
        port = record.port
        spkiPin = record.spkiPin
        regiaName = record.regiaName
        self.since = since
        attempts = 0
        nextAttemptAt = since
        self.keyBlob = keyBlob
        self.hotspotSSIDs = hotspotSSIDs
    }

    /// The old key, restored from the blob.
    public func deviceKey() throws -> any DeviceKey {
        try DeviceKeyStore.key(fromStoredBlob: keyBlob)
    }

    /// The addresses to try: the QR's of a new scan first (the same regia,
    /// where it is now), then the kept ones.
    public func endpoints(firstTrying extra: [MobileEndpoint] = []) -> [MobileEndpoint] {
        var seen = Set<MobileEndpoint>()
        let kept = hosts.compactMap { MobileEndpoint(host: $0, port: port) }
        return (extra + kept).filter { seen.insert($0).inserted }
    }

    /// The regia forgets a phone unused for 180 days (PROTOCOL.md § 9,
    /// `device_unknown`): the record may go then.
    public static let lifetime: TimeInterval = 180 * 24 * 3600

    /// The least time between two attempts set off by events (launch,
    /// foreground, every Wi-Fi change, the hotspot's join loop): they
    /// ignore the pause, but never come in a burst.
    public static let eventSpacing: TimeInterval = 60
    /// How long iOS keeps the hotspot's networks for a regia still to be
    /// told (`hotspotSSIDs`): one evening and its night.
    public static let hotspotKeptFor: TimeInterval = 24 * 3600

    /// The pause after the n-th failed attempt (1-based): growing, then
    /// every half hour.
    public static func pause(afterAttempt n: Int) -> TimeInterval {
        let pauses: [TimeInterval] = [30, 60, 120, 300, 600, 1800]
        return pauses[min(max(n, 1), pauses.count) - 1]
    }

    /// The slot of this record in the `SecretStore`.
    var storageKey: String {
        Self.storageKey(deviceID: deviceID, pin: spkiPin)
    }

    static let storagePrefix = "pending-unpair."

    static func storageKey(deviceID: String, pin: String) -> String {
        let digest = SHA256.hash(data: Data((deviceID + "\n" + pin).utf8))
        return storagePrefix + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

// The key never prints, not even in a failed test expectation.
extension PendingUnpair: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        // not translated: for the developer
        "PendingUnpair(regia: \(regiaName), hosts: \(hosts), attempts: \(attempts), key: <private>)"
    }

    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// The pending unpairings in a `SecretStore` (the Keychain in the app), one
/// item each.
public struct PendingUnpairStore: Sendable {
    let store: any SecretStore

    public init(store: any SecretStore) {
        self.store = store
    }

    /// Every readable record (an unreadable one is dropped: it can never be
    /// sent).
    public func all() -> [PendingUnpair] {
        let keys = (try? store.keys(withPrefix: PendingUnpair.storagePrefix)) ?? []
        var result: [PendingUnpair] = []
        for key in keys {
            guard let data = try? store.data(for: key) else { continue }
            if let pending = try? JSONDecoder().decode(PendingUnpair.self, from: data) {
                result.append(pending)
            } else {
                try? store.delete(key)
            }
        }
        return result.sorted { $0.since < $1.since }
    }

    public func save(_ pending: PendingUnpair) throws {
        try store.set(try JSONEncoder().encode(pending), for: pending.storageKey)
    }

    /// Deletes the record, and the old key with it.
    public func delete(_ pending: PendingUnpair) {
        try? store.delete(pending.storageKey)
    }
}

/// What one `DELETE /me` attempt means (PROTOCOL.md § 11, steps 3-5).
public enum UnpairOutcome: Sendable, Equatable {
    /// The regia has let the phone go (or had already): the record goes.
    case done
    /// It never will through this route: the record goes, the operator can
    /// still press «Scollega» on the regia.
    case giveUp
    /// Not now: kept, tried again later.
    case retryLater

    /// The outcome of an attempt (`SessionClient.unpair` already opened a
    /// new session once on `token_invalid` / `session_expired`, and retried
    /// once after `503`).
    public init(_ result: Result<Unpaired, MobileAPIError>) {
        switch result {
        case .success:
            self = .done
        case .failure(let error):
            switch error {
            case .api(let api):
                switch api.code {
                // Already unpaired, or the regia forgot the phone: done.
                case .deviceRevoked, .deviceUnknown:
                    self = .done
                // The regia knows another key under this id.
                case .signatureInvalid:
                    self = .giveUp
                // A regia older than v1.1.
                case .notFound, .methodNotAllowed:
                    self = .giveUp
                default:
                    self = api.httpStatus == 404 || api.httpStatus == 405 ? .giveUp : .retryLater
                }
            // Another key answers at the regia's address: maybe it regenerated
            // its identity, but just as well ANOTHER regia on the same
            // address (every Windows hotspot is 192.168.137.1). Never a
            // reason to drop the record: later (the 180-day lifetime bounds it).
            case .serverIdentityMismatch:
                self = .retryLater
            // The kept key or id cannot be used: it never will.
            case .invalidArgument:
                self = .giveUp
            // Network, 408, 500, 503, no regia at the addresses, or an
            // answer not understood (it may be the challenge's, not the
            // unpairing's: never taken as «done»): later.
            case .transport, .invalidResponse:
                self = .retryLater
            }
        }
    }
}
