import CutmanAppModel
import CutmanProtocol
import Foundation
import NetworkExtension
import UIKit
import UniformTypeIdentifiers

/// Joins the regia's hotspot with `NEHotspotConfigurationManager` (iOS shows
/// its own «Vuoi collegarti?» alert). Needs the Hotspot Configuration
/// capability (`com.apple.developer.networking.HotspotConfiguration`), which
/// the Personal Team cannot sign: without it `apply` fails or never answers,
/// and the user joins by hand (README § «Hotspot regia»).
///
/// No timeout of its own: iOS may wait for the user's tap on its alert, or
/// never call back. The caller bounds it (the pairing: as long as its
/// by-hand screen lives) by cancelling, which ends the wait with `.failed`
/// (iOS's alert, if still open, still works).
struct LiveHotspotJoining: HotspotJoining {
    /// Set once `apply` said the app cannot join by itself (the missing
    /// entitlement): for the rest of the process every join goes straight
    /// to «by hand».
    private static let unavailable = Flag()

    func join(_ network: HotspotNetwork) async -> HotspotJoinOutcome {
        guard !Self.unavailable.isSet else { return .failed }
        let once = Once()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                once.set(continuation)
                guard !Task.isCancelled else {
                    once.resume(.failed)
                    return
                }
                let configuration = NEHotspotConfiguration(
                    ssid: network.ssid, passphrase: network.passphrase.revealed, isWEP: false)
                // Kept: the phone rejoins it by itself the next evening.
                configuration.joinOnce = false
                NEHotspotConfigurationManager.shared.apply(configuration) { error in
                    if Self.meansUnavailable(error) { Self.unavailable.set() }
                    once.resume(Self.outcome(error))
                }
            }
        } onCancel: {
            once.resume(.failed)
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

    /// Only the error that comes again at every try: the missing
    /// entitlement, which the configuration daemon refuses outside the
    /// framework's own domain. An internal or system-configuration error,
    /// a refusal by the user, a wrong password, a network out of range:
    /// those may change, the next pairing asks iOS again.
    static func meansUnavailable(_ error: (any Error)?) -> Bool {
        guard let error else { return false }
        return (error as NSError).domain != NEHotspotConfigurationErrorDomain
    }

    /// A flag for the whole process.
    private final class Flag: @unchecked Sendable {
        // @unchecked: `value` is touched only under `lock`.
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    /// Resumes the continuation once: the first of the callback and the
    /// caller's cancel (a cancel before the continuation is set is kept).
    private final class Once: @unchecked Sendable {
        // @unchecked: `continuation` and `early` are touched only under `lock`.
        private let lock = NSLock()
        private var continuation: CheckedContinuation<HotspotJoinOutcome, Never>?
        private var early: HotspotJoinOutcome?

        func set(_ continuation: CheckedContinuation<HotspotJoinOutcome, Never>) {
            let ready: HotspotJoinOutcome? = lock.withLock {
                if let early { return early }
                self.continuation = continuation
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }

        func resume(_ outcome: HotspotJoinOutcome) {
            let waiting: CheckedContinuation<HotspotJoinOutcome, Never>? = lock.withLock {
                guard let continuation else {
                    if early == nil { early = outcome }
                    return nil
                }
                self.continuation = nil
                early = outcome
                return continuation
            }
            waiting?.resume(returning: outcome)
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
