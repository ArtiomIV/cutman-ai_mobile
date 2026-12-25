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

    /// «Invio automatico» (ARCHITETTURA § 5.3).
    public var autoSend: AutoSendState? {
        get { read("autoSend", as: AutoSendState.self) }
        nonmutating set { write(newValue, "autoSend") }
    }

    /// The last takes of the app's camera, oldest first.
    var cameraTakes: [CameraTake] {
        get { read("cameraTakes", as: [CameraTake].self) ?? [] }
        nonmutating set { write(newValue, "cameraTakes") }
    }

    /// «Usa la regia»; `nil`: never chosen.
    public var usesRegia: Bool? {
        get { read("usesRegia", as: Bool.self) }
        nonmutating set { write(newValue, "usesRegia") }
    }

    /// What the older version kept: a date with no evening. Never on again.
    var oldAutoSendSince: Date? {
        get { read("autoSendSince", as: Date.self) }
        nonmutating set { write(newValue, "autoSendSince") }
    }

    /// Never written by the older version: missing, the cleaning is to do.
    var oldQueueCleanup: OldQueueCleanup? {
        get { read("oldQueueCleanup", as: OldQueueCleanup.self) }
        nonmutating set { write(newValue, "oldQueueCleanup") }
    }

    /// What happened while nobody was looking, still to say.
    var news: [Unsaid] {
        get { read("unsaidNews", as: [Unsaid].self) ?? [] }
        nonmutating set { write(newValue, "unsaidNews") }
    }

    /// The same as an older version kept it: whole sentences, in Italian. Said
    /// as they are, never written again.
    var oldUnsaid: [String] {
        get { read("unsaid", as: [String].self) ?? [] }
        // not translated: a key
        nonmutating set { write(newValue.isEmpty ? nil : newValue, "unsaid") }
    }

    /// All of it, in words.
    var unsaid: [String] { oldUnsaid + news.map(\.text) }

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

    /// The SHA-256 (hex) of a device key «Scollega» could not delete from
    /// the Keychain: never used for a new pairing (PROTOCOL.md § 11.2); the
    /// next pairing deletes it first, or refuses. Not a secret.
    public var retiredDeviceKey: String? {
        get { read("retiredDeviceKey", as: String.self) }
        nonmutating set { write(newValue, "retiredDeviceKey") }
    }

    /// A regia answered this phone at least once (pairing or `/me`): before
    /// that, «no answer» most often means the «Rete locale» permission.
    public var regiaReached: Bool {
        get { read("regiaReached", as: Bool.self) ?? false }
        nonmutating set { write(newValue, "regiaReached") }
    }

    /// Uploads removed from the list that the regia could not be told about
    /// yet (no answer, or the upload in an evening not open now). Sent again
    /// when that regia answers; the oldest dropped past `maxPendingCancels`
    /// or `pendingCancelLifetime`.
    public var pendingCancels: [PendingCancel] {
        get { read("pendingCancels", as: [PendingCancel].self) ?? [] }
        nonmutating set { write(newValue, "pendingCancels") }
    }

    public static let maxPendingCancels = 200
    public static let pendingCancelLifetime: TimeInterval = 14 * 24 * 3600

    public func addPendingCancel(_ cancel: PendingCancel) {
        var all = pendingCancels.filter { $0.uploadID != cancel.uploadID || $0.registration != cancel.registration }
        all.append(cancel)
        pendingCancels = Array(all.suffix(Self.maxPendingCancels))
    }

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

/// An upload to cancel on the regia when it answers again. Not secret: the
/// upload id alone allows nothing without the device's session.
public struct PendingCancel: Codable, Sendable, Hashable {
    public var uploadID: String
    /// `PairingRecord.sessionTokenKey` of the pairing it belongs to: only
    /// that pairing's session may send it.
    public var registration: String
    public var since: Date

    public init(uploadID: String, registration: String, since: Date) {
        self.uploadID = uploadID
        self.registration = registration
        self.since = since
    }
}
