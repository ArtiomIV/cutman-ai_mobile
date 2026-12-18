import Foundation
import Security

/// Where the phone keeps its secrets: the device key blob, the session token,
/// the upload tokens (CLAUDE.md rule 6: only in the Keychain).
public protocol SecretStore: Sendable {
    /// The stored value, or `nil` when there is none.
    func data(for key: String) throws -> Data?
    /// Stores `data`, replacing any previous value.
    func set(_ data: Data, for key: String) throws
    /// Removes the value; removing a missing value is not an error.
    func delete(_ key: String) throws
    /// The stored keys that start with `prefix` (never the values), sorted.
    func keys(withPrefix prefix: String) throws -> [String]
}

extension SecretStore {
    public func string(for key: String) throws -> String? {
        guard let data = try data(for: key) else { return nil }
        guard let text = String(data: data, encoding: .utf8) else { throw SecretStoreError.notText }
        return text
    }

    public func set(_ string: String, for key: String) throws {
        try set(Data(string.utf8), for: key)
    }
}

public enum SecretStoreError: Error, Sendable, Equatable {
    /// A Keychain call failed with this `OSStatus`.
    case keychain(OSStatus)
    /// The stored value is not UTF-8 text.
    case notText
}

/// The real store: generic passwords in the Keychain, readable after the
/// first unlock (background uploads run while the phone is locked), never
/// synced to iCloud nor restored on another device.
public struct KeychainSecretStore: SecretStore {
    public let service: String

    public init(service: String = "com.artiomivanov.cutmanai.protocol") {
        self.service = service
    }

    private func baseQuery(_ key: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
            // On macOS this selects the iOS-style keychain (needs a signed,
            // entitled app); on iOS it is the only keychain.
            kSecUseDataProtectionKeychain: true,
        ]
    }

    public func data(for key: String) throws -> Data? {
        var query = baseQuery(key)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data else { throw SecretStoreError.keychain(errSecInternalError) }
            return data
        case errSecItemNotFound:
            return nil
        default:
            throw SecretStoreError.keychain(status)
        }
    }

    public func set(_ data: Data, for key: String) throws {
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let updated = SecItemUpdate(baseQuery(key) as CFDictionary, attributes as CFDictionary)
        switch updated {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var query = baseQuery(key)
            query.merge(attributes) { _, new in new }
            let added = SecItemAdd(query as CFDictionary, nil)
            guard added == errSecSuccess else { throw SecretStoreError.keychain(added) }
        default:
            throw SecretStoreError.keychain(updated)
        }
    }

    public func delete(_ key: String) throws {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw SecretStoreError.keychain(status)
        }
    }

    public func keys(withPrefix prefix: String) throws -> [String] {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecUseDataProtectionKeychain: true,
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitAll,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let items = result as? [[CFString: Any]] else { throw SecretStoreError.keychain(errSecInternalError) }
            return items.compactMap { $0[kSecAttrAccount] as? String }.filter { $0.hasPrefix(prefix) }.sorted()
        case errSecItemNotFound:
            return []
        default:
            throw SecretStoreError.keychain(status)
        }
    }

    /// The accessibility class of a stored item (for tests).
    public func accessibility(of key: String) throws -> String? {
        var query = baseQuery(key)
        query[kSecReturnAttributes] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let attributes = result as? [CFString: Any] else {
            throw SecretStoreError.keychain(status)
        }
        return attributes[kSecAttrAccessible] as? String
    }
}

/// A store in memory, for tests and previews.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    // @unchecked: every access to `values` goes through `lock`.
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    public init() {}

    public func data(for key: String) throws -> Data? {
        lock.withLock { values[key] }
    }

    public func set(_ data: Data, for key: String) throws {
        lock.withLock { values[key] = data }
    }

    public func delete(_ key: String) throws {
        lock.withLock { _ = values.removeValue(forKey: key) }
    }

    public func keys(withPrefix prefix: String) throws -> [String] {
        lock.withLock { values.keys.filter { $0.hasPrefix(prefix) }.sorted() }
    }

    public var keys: Set<String> {
        lock.withLock { Set(values.keys) }
    }
}
