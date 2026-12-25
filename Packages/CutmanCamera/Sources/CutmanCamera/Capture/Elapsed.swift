import Foundation

extension ContinuousClock.Instant {
    /// Since then, for the journal: «312 ms».
    var elapsed: String { "\(Int((duration(to: .now) / .milliseconds(1)).rounded())) ms" }
}
