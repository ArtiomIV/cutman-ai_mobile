import CallKit
import Observation

/// Whether a phone call is going on, also of an app that uses the calls of iOS
/// (FaceTime, WhatsApp). Never who it is with.
@MainActor
@Observable
final class PhoneCalls: NSObject, CXCallObserverDelegate {
    /// Answered, or made from here: one that only rings has not the sound.
    private(set) var isInCall = false
    @ObservationIgnored var changed: (@MainActor () -> Void)?
    @ObservationIgnored private let observer: CXCallObserver?

    /// - Parameter isLive: false = only what `set` says (tests, fixtures).
    init(isLive: Bool = false) {
        observer = isLive ? CXCallObserver() : nil
        super.init()
        observer?.setDelegate(self, queue: .main)
        read()
    }

    func set(_ isInCall: Bool) {
        guard isInCall != self.isInCall else { return }
        self.isInCall = isInCall
        changed?()
    }

    private func read() {
        guard let observer else { return }
        set(observer.calls.contains { !$0.hasEnded && ($0.hasConnected || $0.isOutgoing) })
    }

    nonisolated func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        // The queue given above is the main one.
        MainActor.assumeIsolated { read() }
    }
}
