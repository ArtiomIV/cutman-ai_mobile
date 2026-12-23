import Foundation

/// How long the phone can still record. A video exists up to three times until
/// the regia has it: the original, the parts to send, the gallery copy.
public struct SpaceBudget: Sendable, Equatable {
    public static let reserve: Int64 = 1024 * 1024 * 1024
    public static let warningMinutes = 10.0
    public static let stopMinutes = 1.0

    public enum Level: Sendable, Equatable {
        case enough
        case warning(minutes: Int)
        /// Recording stops, or cannot start.
        case stop
    }

    public var freeBytes: Int64
    public var bytesPerMinute: Int64
    public var galleryCopy: Bool

    public init(freeBytes: Int64, bytesPerMinute: Int64, galleryCopy: Bool) {
        self.freeBytes = freeBytes
        self.bytesPerMinute = max(1, bytesPerMinute)
        self.galleryCopy = galleryCopy
    }

    /// - Parameter pendingBytes: what the recording in progress has written:
    ///   its other copies still have to fit.
    public func minutesLeft(pendingBytes: Int64 = 0) -> Double {
        let copies: Int64 = galleryCopy ? 3 : 2
        let usable = freeBytes - Self.reserve - pendingBytes * (copies - 1)
        return max(0, Double(usable) / Double(bytesPerMinute * copies))
    }

    public func level(pendingBytes: Int64 = 0) -> Level {
        let minutes = minutesLeft(pendingBytes: pendingBytes)
        if minutes <= Self.stopMinutes { return .stop }
        return minutes <= Self.warningMinutes ? .warning(minutes: Int(minutes)) : .enough
    }
}
