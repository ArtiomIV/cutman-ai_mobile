import CutmanProtocol
import Foundation

/// What the phone keeps of an accepted pairing: who it is for that regia and
/// how to reach and trust it. Not secret by itself (the device key and the
/// tokens are), but it lives in the same Keychain so «Scollega» clears one
/// place.
public struct PairingRecord: Codable, Sendable, Hashable {
    public var deviceID: String
    /// The regia's addresses: the one that answered at pairing first, then
    /// the others of the QR in their order.
    public var hosts: [String]
    public var port: Int
    /// The QR's `spki`: the only server key the phone trusts.
    public var spkiPin: String
    public var regiaName: String
    public var pairedAt: Date

    public init(deviceID: String, hosts: [String], port: Int, spkiPin: String, regiaName: String, pairedAt: Date) {
        self.deviceID = deviceID
        self.hosts = hosts
        self.port = port
        self.spkiPin = spkiPin
        self.regiaName = regiaName
        self.pairedAt = pairedAt
    }

    /// The address the app talks to (the one that answered at pairing).
    public var endpoint: MobileEndpoint? {
        hosts.first.flatMap { MobileEndpoint(host: $0, port: port) }
    }

    /// Where this pairing's session token lives: one slot per (device id,
    /// regia pin), so a token of one regia is never sent to another. Also
    /// the tag of the regia's cancels still to send.
    public var sessionTokenKey: String {
        SessionClient.tokenStorageKey(deviceID: deviceID, pin: spkiPin)
    }

    /// The same phone on the same regia: its upload tokens stay valid.
    public func isSameRegistration(as other: PairingRecord) -> Bool {
        deviceID == other.deviceID && spkiPin == other.spkiPin
    }
}

/// The record in a `SecretStore` (the Keychain in the app).
public struct PairingRecordStore: Sendable {
    public static let storageKey = "pairing-record"
    let store: any SecretStore

    public init(store: any SecretStore) {
        self.store = store
    }

    /// The saved record; `nil` when there is none or it cannot be read (an
    /// unreadable record means pairing again, never a crash).
    public func load() -> PairingRecord? {
        (try? loadChecked()) ?? nil
    }

    /// The saved record, `nil` when there is none or its bytes are not a
    /// record; THROWS when the store itself could not be read (the Keychain
    /// before the first unlock): that is not «not paired», ask again later.
    public func loadChecked() throws -> PairingRecord? {
        guard let data = try store.data(for: Self.storageKey) else { return nil }
        return try? JSONDecoder().decode(PairingRecord.self, from: data)
    }

    public func save(_ record: PairingRecord) throws {
        try store.set(try JSONEncoder().encode(record), for: Self.storageKey)
    }

    public func delete() throws {
        try store.delete(Self.storageKey)
    }
}
