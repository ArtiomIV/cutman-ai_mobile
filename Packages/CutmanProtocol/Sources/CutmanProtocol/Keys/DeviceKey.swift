import CryptoKit
import Foundation
import Security

/// The phone's P-256 signing key (PROTOCOL.md § 4-5): its public half is sent
/// once at pairing, the private half signs every session challenge.
public protocol DeviceKey: Sendable {
    /// DER SubjectPublicKeyInfo (91 bytes): `public_key` of `POST /pairing`,
    /// after standard base64.
    var publicKeyDER: Data { get }
    /// DER ECDSA P-256/SHA-256 signature of `message` (hashed here: pass the
    /// message, not a digest).
    func sign(_ message: Data) throws -> Data
}

extension DeviceKey {
    /// `public_key` as `POST /pairing` wants it: standard base64 with padding.
    public var publicKeyBase64: String { publicKeyDER.base64EncodedString() }
}

/// The production key: created inside the Secure Enclave, never leaves it.
/// `dataRepresentation` is an opaque blob that only this device's Secure
/// Enclave can use; it is what the Keychain keeps.
public struct SecureEnclaveDeviceKey: DeviceKey {
    private let key: SecureEnclave.P256.Signing.PrivateKey

    /// A new key. Usable after the first unlock (background uploads re-open
    /// the session while the phone is locked), never synced or migrated to
    /// another device.
    public static func create() throws -> SecureEnclaveDeviceKey {
        var error: Unmanaged<CFError>?
        guard
            let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, &error)
        else {
            throw DeviceKeyError.accessControl
        }
        return SecureEnclaveDeviceKey(key: try SecureEnclave.P256.Signing.PrivateKey(accessControl: access))
    }

    public init(dataRepresentation: Data) throws {
        key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: dataRepresentation)
    }

    private init(key: SecureEnclave.P256.Signing.PrivateKey) {
        self.key = key
    }

    public var dataRepresentation: Data { key.dataRepresentation }
    public var publicKeyDER: Data { key.publicKey.derRepresentation }

    public func sign(_ message: Data) throws -> Data {
        try key.signature(for: message).derRepresentation
    }
}

#if targetEnvironment(simulator) || os(macOS)
    /// A software key, for the tests and for a simulator or Mac without a
    /// Secure Enclave (the simulator has one when its Mac has a T2 or Apple
    /// silicon).
    ///
    /// Internal and compiled ONLY for the simulator and macOS: in a build for
    /// a real iPhone the type does not exist, so no code can create, restore
    /// or use a software key there (CLAUDE.md rule 6). Tests reach it through
    /// `@testable import`.
    struct SoftwareDeviceKey: DeviceKey {
        private let key: P256.Signing.PrivateKey

        init() {
            key = P256.Signing.PrivateKey()
        }

        init(rawRepresentation: Data) throws {
            key = try P256.Signing.PrivateKey(rawRepresentation: rawRepresentation)
        }

        var rawRepresentation: Data { key.rawRepresentation }
        var publicKeyDER: Data { key.publicKey.derRepresentation }

        func sign(_ message: Data) throws -> Data {
            try key.signature(for: message).derRepresentation
        }
    }

    extension SoftwareDeviceKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        var description: String { "SoftwareDeviceKey(<private>)" }
        var debugDescription: String { description }
        var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
    }
#endif

// Keys never print their material: a failed test expectation or a log line
// shows only the kind of key.
extension SecureEnclaveDeviceKey: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "SecureEnclaveDeviceKey(<private>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

public enum DeviceKeyError: Error, Sendable, Equatable {
    /// The access control of the Secure Enclave key could not be built.
    case accessControl
    /// No usable Secure Enclave, and no software key allowed: always the
    /// case on a real iPhone without one.
    case secureEnclaveUnavailable
    /// The stored key is not readable (wrong format or another device's).
    case unreadableStoredKey
    /// No key is stored (`load`, which never creates one).
    case missing
}

/// Loads the phone's key from a `SecretStore`, or creates and stores it.
///
/// One item, `storageKey`: a kind byte (1 = Secure Enclave blob, 2 = software
/// raw key) followed by the key data. An existing key is always reused (a new
/// key means pairing again); an unreadable one is an error, never silently
/// replaced. The Secure Enclave is used whenever it is available (also on a
/// simulator whose Mac has one). A software key exists only in simulator and
/// macOS builds, and only where there is no Secure Enclave.
public enum DeviceKeyStore {
    public static let storageKey = "device-signing-key"

    enum Kind: UInt8 {
        case secureEnclave = 1
        case software = 2
    }

    /// The app's only entry point: the Secure Enclave when available, else
    /// (simulator and macOS builds only) a software key.
    public static func loadOrCreate(in store: any SecretStore) throws -> any DeviceKey {
        try loadOrCreate(in: store, useSecureEnclave: SecureEnclave.isAvailable, allowSoftwareKey: true)
    }

    /// For tests: injects whether the Secure Enclave is used and whether a
    /// software key may be created or restored. In a real-iPhone build a
    /// software key is refused whatever `allowSoftwareKey` says.
    static func loadOrCreate(
        in store: any SecretStore,
        useSecureEnclave: Bool,
        allowSoftwareKey: Bool
    ) throws -> any DeviceKey {
        if let stored = try store.data(for: storageKey) {
            return try restore(stored, allowSoftwareKey: allowSoftwareKey)
        }
        if useSecureEnclave {
            let key = try SecureEnclaveDeviceKey.create()
            try store.set(Data([Kind.secureEnclave.rawValue]) + key.dataRepresentation, for: storageKey)
            return key
        }
        #if targetEnvironment(simulator) || os(macOS)
            guard allowSoftwareKey else { throw DeviceKeyError.secureEnclaveUnavailable }
            let key = SoftwareDeviceKey()
            try store.set(Data([Kind.software.rawValue]) + key.rawRepresentation, for: storageKey)
            return key
        #else
            throw DeviceKeyError.secureEnclaveUnavailable
        #endif
    }

    /// The stored key, never a new one: a paired phone whose key is gone
    /// must pair again, and a new key would only earn `signature_invalid`.
    /// Throws `DeviceKeyError.missing` when there is none, and the store's
    /// error when it cannot be read (e.g. the Keychain still locked).
    public static func load(from store: any SecretStore) throws -> any DeviceKey {
        guard let stored = try store.data(for: storageKey) else { throw DeviceKeyError.missing }
        return try restore(stored, allowSoftwareKey: true)
    }

    /// Forgets the key (before pairing again from scratch).
    public static func delete(from store: any SecretStore) throws {
        try store.delete(storageKey)
    }

    /// The stored key as it is kept (kind byte + key data), or `nil` when
    /// there is none. «Scollega» moves it, opaque, into the record of the
    /// unpairing still to tell the regia (PROTOCOL.md § 11): it only signs
    /// that retry's challenge and is never used to pair again. The blob of
    /// a Secure Enclave key is usable only by this device's Secure Enclave.
    public static func storedBlob(in store: any SecretStore) throws -> Data? {
        try store.data(for: storageKey)
    }

    /// The key of a blob from `storedBlob(in:)`. Throws
    /// `DeviceKeyError.unreadableStoredKey` for a blob that is not a key.
    public static func key(fromStoredBlob blob: Data) throws -> any DeviceKey {
        try restore(blob, allowSoftwareKey: true)
    }

    private static func restore(_ stored: Data, allowSoftwareKey: Bool) throws -> any DeviceKey {
        guard let first = stored.first, let kind = Kind(rawValue: first) else {
            throw DeviceKeyError.unreadableStoredKey
        }
        let body = Data(stored.dropFirst())
        switch kind {
        case .secureEnclave:
            guard let key = try? SecureEnclaveDeviceKey(dataRepresentation: body) else {
                throw DeviceKeyError.unreadableStoredKey
            }
            return key
        case .software:
            #if targetEnvironment(simulator) || os(macOS)
                guard allowSoftwareKey else { throw DeviceKeyError.secureEnclaveUnavailable }
                guard let key = try? SoftwareDeviceKey(rawRepresentation: body) else {
                    throw DeviceKeyError.unreadableStoredKey
                }
                return key
            #else
                throw DeviceKeyError.secureEnclaveUnavailable
            #endif
        }
    }
}

/// The bytes the phone signs to open a session (PROTOCOL.md § 5):
///
///     "cutman-mobile-session-v1\n" || nonce (32 raw bytes) || device_id (ASCII)
public enum SessionMessage {
    public static let prefix = Data("cutman-mobile-session-v1\n".utf8)

    public enum BuildError: Error, Sendable, Equatable {
        case invalidNonce
        case invalidDeviceID
    }

    public static func build(nonce: Data, deviceID: String) throws(BuildError) -> Data {
        guard nonce.count == 32 else { throw .invalidNonce }
        guard Base64URL.isID(deviceID) else { throw .invalidDeviceID }
        return prefix + nonce + Data(deviceID.utf8)
    }

    /// `nonce` as `POST /session/challenge` returns it: standard base64.
    public static func build(nonceBase64: String, deviceID: String) throws(BuildError) -> Data {
        guard let nonce = Data(base64Encoded: nonceBase64), nonce.base64EncodedString() == nonceBase64 else {
            throw .invalidNonce
        }
        return try build(nonce: nonce, deviceID: deviceID)
    }

    /// The `signature` field of `POST /session`: the key's DER signature of
    /// the message, standard base64.
    public static func signature(
        nonceBase64: String, deviceID: String, key: any DeviceKey
    ) throws -> String {
        try key.sign(build(nonceBase64: nonceBase64, deviceID: deviceID)).base64EncodedString()
    }
}
