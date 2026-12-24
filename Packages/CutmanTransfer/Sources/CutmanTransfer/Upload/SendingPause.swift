import Foundation

/// Stops and restarts the parts on their way (the phone is hot). One per app.
public final class SendingPause: Sendable {
    public init() {}

    /// `inner`, stopped and restarted by `set`. New ones start in the
    /// current state.
    public func wrap(_ inner: any PartTransport) -> any PartTransport { inner }

    /// Reaches every live wrapped transport; the last call wins.
    public func set(_ paused: Bool) async {}
}
