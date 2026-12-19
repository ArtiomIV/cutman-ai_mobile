import CryptoKit
import CutmanProtocol
import Foundation

/// How iOS was asked to join the regia's hotspot.
public enum HotspotJoinOutcome: Sendable, Equatable {
    /// iOS joined it (or the phone was on it already).
    case joined
    /// Refused, failed, not allowed (no Hotspot capability) or no answer in
    /// time: the user joins by hand.
    case failed
}

/// Joins a Wi-Fi network. Live: `NEHotspotConfigurationManager` (App/Glue,
/// needs the Hotspot Configuration capability, T16.17); tests: a fake.
public protocol HotspotJoining: Sendable {
    func join(_ network: HotspotNetwork) async -> HotspotJoinOutcome
    /// Removes the network iOS keeps for `ssid` («Scollega», the regia
    /// removed the phone): the phone no longer rejoins it by itself.
    func forget(ssid: String) async
}

extension HotspotJoining {
    public func forget(ssid: String) async {}
}

/// No automatic join: the user always joins by hand (the default, and the
/// app while the capability is off).
public struct ManualHotspotJoining: HotspotJoining {
    public init() {}
    public func join(_ network: HotspotNetwork) async -> HotspotJoinOutcome { .failed }
}

/// Puts the hotspot's password on the pasteboard, for the user to paste in
/// Settings › Wi-Fi. Live: `UIPasteboard`, this device only, expiring.
public protocol PasswordPasteboard: Sendable {
    func copy(_ password: Secret, expiresAfter seconds: TimeInterval) async
}

public struct NoPasteboard: PasswordPasteboard {
    public init() {}
    public func copy(_ password: Secret, expiresAfter seconds: TimeInterval) async {}
}

/// The hotspot of each paired regia, in the Keychain only (one entry per
/// regia, keyed by its pin), so the phone can join it again when the regia
/// is out of reach. Removed with the pairing.
public struct HotspotCredentialStore: Sendable {
    let store: any SecretStore

    public init(store: any SecretStore) {
        self.store = store
    }

    static let prefix = "hotspot."

    static func key(pin: String) -> String {
        let digest = SHA256.hash(data: Data(pin.utf8))
        return prefix + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    public func network(pin: String) -> HotspotNetwork? {
        guard let data = try? store.data(for: Self.key(pin: pin)) else { return nil }
        return try? JSONDecoder().decode(HotspotNetwork.self, from: data)
    }

    public func save(_ network: HotspotNetwork, pin: String) throws {
        try store.set(try JSONEncoder().encode(network), for: Self.key(pin: pin))
    }

    public func delete(pin: String) {
        try? store.delete(Self.key(pin: pin))
    }

    /// Every hotspot kept (one per regia; in practice the paired one).
    public func all() -> [HotspotNetwork] {
        let keys = (try? store.keys(withPrefix: Self.prefix)) ?? []
        return keys.compactMap { key in
            (try? store.data(for: key)).flatMap { $0 }.flatMap { try? JSONDecoder().decode(HotspotNetwork.self, from: $0) }
        }
    }

    /// Every regia's hotspot («Scollega», the regia revoked the phone).
    public func deleteAll() {
        let keys = (try? store.keys(withPrefix: Self.prefix)) ?? []
        for key in keys { try? store.delete(key) }
    }
}

/// Wakes a waiting loop early (the Wi-Fi changed, the app came back), or
/// after `delay`. A wake while nobody waits is kept for the next wait.
@MainActor
final class Wakeup {
    private var continuation: CheckedContinuation<Void, Never>?
    private var pending = false
    private var ticket = 0
    /// The sleep of the wait in progress: cancelled when the wait ends
    /// another way (a wake, a cancellation), so no sleep outlives its wait.
    private var sleeper: Task<Void, Never>?
    /// How the wait in progress ended: woken (`true`) or not.
    private var woken = false

    /// `true`: woken (`wake`, now or before the wait); `false`: the time
    /// passed, or the wait was cancelled.
    @discardableResult
    func wait(upTo delay: Duration, sleep: @escaping @Sendable (Duration) async -> Void) async -> Bool {
        if pending {
            pending = false
            return true
        }
        ticket += 1
        let mine = ticket
        woken = false
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                self.continuation = continuation
                sleeper = Task { @MainActor [weak self] in
                    await sleep(delay)
                    self?.fire(ticket: mine, slept: true)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.fire(ticket: mine, slept: false) }
        }
        return woken
    }

    /// Something changed: the loop tries now.
    func wake() {
        if let continuation {
            self.continuation = nil
            woken = true
            endSleep()
            continuation.resume()
        } else {
            pending = true
        }
    }

    private func fire(ticket mine: Int, slept: Bool) {
        guard mine == ticket, let continuation else { return }
        self.continuation = nil
        if slept { sleeper = nil } else { endSleep() }
        continuation.resume()
    }

    private func endSleep() {
        sleeper?.cancel()
        sleeper = nil
    }
}
