import Foundation

/// Where the app keeps its small, NOT secret choices. `UserDefaults` in the
/// app; in memory for tests and fixtures.
public protocol KeyValueStore: Sendable {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
}

/// `UserDefaults` (thread-safe; marked here because the SDK does not say so).
public struct UserDefaultsStore: KeyValueStore, @unchecked Sendable {
    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func data(forKey key: String) -> Data? {
        defaults.data(forKey: key)
    }

    public func set(_ data: Data?, forKey key: String) {
        if let data {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

public final class InMemoryKeyValueStore: KeyValueStore, @unchecked Sendable {
    // @unchecked: `values` is touched only under `lock`.
    private let lock = NSLock()
    private var values: [String: Data] = [:]

    public init() {}

    public func data(forKey key: String) -> Data? {
        lock.withLock { values[key] }
    }

    public func set(_ data: Data?, forKey key: String) {
        lock.withLock { values[key] = data }
    }
}

/// The app's choices, typed.
public struct AppPreferences: Sendable {
    let store: any KeyValueStore

    public init(store: any KeyValueStore) {
        self.store = store
    }

    private func read<T: Decodable>(_ key: String, as type: T.Type) -> T? {
        store.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private func write<T: Encodable>(_ value: T?, _ key: String) {
        store.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }

    /// When «Invio automatico» was turned on; `nil` when off. Only videos
    /// recorded from then on leave by themselves (ARCHITETTURA § 5.3).
    public var autoSendSince: Date? {
        get { read("autoSendSince", as: Date.self) }
        nonmutating set { write(newValue, "autoSendSince") }
    }

    /// Recordings the videomaker took off the list: «Invio automatico» never
    /// queues them again (picking one by hand does).
    public var dismissedRecordings: Set<String> {
        get { read("dismissedRecordings", as: Set<String>.self) ?? [] }
        nonmutating set { write(newValue, "dismissedRecordings") }
    }

    /// Names of the evenings seen in `/me`, by event id, to tell which
    /// evening a waiting video belongs to. The latest `maxEventNames` only.
    public var eventNames: [String: String] {
        get { read("eventNames", as: [String: String].self) ?? [:] }
        nonmutating set { write(newValue, "eventNames") }
    }

    public static let maxEventNames = 30

    public func remember(eventID: String, name: String) {
        var names = eventNames
        guard names[eventID] != name else { return }
        if names.count >= Self.maxEventNames, names[eventID] == nil, let drop = names.keys.sorted().first {
            names[drop] = nil
        }
        names[eventID] = name
        eventNames = names
    }
}
