import CutmanAppModel
import CutmanProtocol
import Foundation
import NetworkExtension
import UIKit
import UniformTypeIdentifiers

/// Joins the regia's hotspot with `NEHotspotConfigurationManager` (iOS shows
/// its own «Vuoi collegarti?» alert). Needs the Hotspot Configuration
/// capability (`com.apple.developer.networking.HotspotConfiguration`), which
/// the Personal Team cannot sign: without it `apply` fails, and the app asks
/// the user to join by hand (README § «Hotspot regia»).
struct LiveHotspotJoining: HotspotJoining {
    /// iOS may never call back: our own bound, short (the user is then told
    /// how to join by hand; iOS's alert, if still open, still works).
    var timeout: Duration = .seconds(5)

    /// Set once `apply` said the app cannot join by itself (no Hotspot
    /// Configuration entitlement: the Personal Team; an internal error):
    /// for the rest of the process every join goes straight to «by hand».
    private static let unavailable = Flag()

    func join(_ network: HotspotNetwork) async -> HotspotJoinOutcome {
        guard !Self.unavailable.isSet else { return .failed }
        let once = Once()
        let timeout = timeout
        return await withCheckedContinuation { continuation in
            once.set(continuation)
            let configuration = NEHotspotConfiguration(
                ssid: network.ssid, passphrase: network.passphrase.revealed, isWEP: false)
            // Kept: the phone rejoins it by itself the next evening.
            configuration.joinOnce = false
            NEHotspotConfigurationManager.shared.apply(configuration) { error in
                if Self.meansUnavailable(error) { Self.unavailable.set() }
                once.resume(Self.outcome(error))
            }
            once.bound(after: timeout)
        }
    }

    func forget(ssid: String) async {
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
    }

    /// No error, or «already associated»: on the network. Anything else
    /// (refused by the user, not allowed, invalid, internal): by hand. The
    /// error is never logged: its text may carry the network's details.
    static func outcome(_ error: (any Error)?) -> HotspotJoinOutcome {
        guard let error else { return .joined }
        let ns = error as NSError
        if ns.domain == NEHotspotConfigurationErrorDomain,
            ns.code == NEHotspotConfigurationError.alreadyAssociated.rawValue
        {
            return .joined
        }
        return .failed
    }

    /// The errors that will come again at every try: the missing
    /// entitlement shows as an internal error (or one outside the
    /// framework's domain). A refusal by the user, a wrong password, a
    /// network out of range: those may change.
    static func meansUnavailable(_ error: (any Error)?) -> Bool {
        guard let error else { return false }
        let ns = error as NSError
        guard ns.domain == NEHotspotConfigurationErrorDomain else { return true }
        return ns.code == NEHotspotConfigurationError.internal.rawValue
            || ns.code == NEHotspotConfigurationError.systemConfiguration.rawValue
    }

    /// A flag for the whole process.
    private final class Flag: @unchecked Sendable {
        // @unchecked: `value` is touched only under `lock`.
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    /// Resumes the continuation once: the first of the callback and the timeout.
    private final class Once: @unchecked Sendable {
        // @unchecked: `continuation` is touched only under `lock`.
        private let lock = NSLock()
        private var continuation: CheckedContinuation<HotspotJoinOutcome, Never>?

        func set(_ continuation: CheckedContinuation<HotspotJoinOutcome, Never>) {
            lock.withLock { self.continuation = continuation }
        }

        private var timer: Task<Void, Never>?

        func resume(_ outcome: HotspotJoinOutcome) {
            let (waiting, timer) = lock.withLock {
                defer {
                    continuation = nil
                    self.timer = nil
                }
                return (continuation, self.timer)
            }
            timer?.cancel()  // the bound's sleep ends with the answer
            waiting?.resume(returning: outcome)
        }

        func bound(after delay: Duration) {
            let task = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                self?.resume(.failed)
            }
            lock.withLock { timer = task }
        }
    }
}

/// «Copia password»: on this device only (never Handoff's universal
/// clipboard), and gone after the given time.
struct LivePasswordPasteboard: PasswordPasteboard {
    func copy(_ password: Secret, expiresAfter seconds: TimeInterval) async {
        await MainActor.run {
            UIPasteboard.general.setItems(
                [[UTType.plainText.identifier: password.revealed]],
                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(seconds)])
        }
    }
}
