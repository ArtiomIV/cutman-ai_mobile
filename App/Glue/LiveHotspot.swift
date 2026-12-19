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
    /// iOS may never call back (the alert left open): our own bound.
    var timeout: Duration = .seconds(30)

    func join(_ network: HotspotNetwork) async -> HotspotJoinOutcome {
        let once = Once()
        return await withCheckedContinuation { continuation in
            once.set(continuation)
            let configuration = NEHotspotConfiguration(
                ssid: network.ssid, passphrase: network.passphrase.revealed, isWEP: false)
            // Kept: the phone rejoins it by itself the next evening.
            configuration.joinOnce = false
            NEHotspotConfigurationManager.shared.apply(configuration) { error in
                once.resume(Self.outcome(error))
            }
            Task {
                try? await Task.sleep(for: timeout)
                once.resume(.failed)
            }
        }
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

    /// Resumes the continuation once: the first of the callback and the timeout.
    private final class Once: @unchecked Sendable {
        // @unchecked: `continuation` is touched only under `lock`.
        private let lock = NSLock()
        private var continuation: CheckedContinuation<HotspotJoinOutcome, Never>?

        func set(_ continuation: CheckedContinuation<HotspotJoinOutcome, Never>) {
            lock.withLock { self.continuation = continuation }
        }

        func resume(_ outcome: HotspotJoinOutcome) {
            let waiting = lock.withLock {
                defer { continuation = nil }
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
