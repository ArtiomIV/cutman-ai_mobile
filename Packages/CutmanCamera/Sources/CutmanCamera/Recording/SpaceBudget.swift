import Foundation

/// How long the phone, or a drive, can still record. On the phone a video
/// exists up to three times until the regia has it: the original, the parts to
/// send, the gallery copy.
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
    /// Written here while recording, by all the files of the take.
    public var writtenPerMinute: Int64
    /// Needed here after the stop, for every minute recorded.
    public var neededLaterPerMinute: Int64

    public init(freeBytes: Int64, writtenPerMinute: Int64, neededLaterPerMinute: Int64) {
        self.freeBytes = freeBytes
        self.writtenPerMinute = writtenPerMinute
        self.neededLaterPerMinute = neededLaterPerMinute
    }

    /// One Standard file, for the regia.
    public init(freeBytes: Int64, bytesPerMinute: Int64, galleryCopy: Bool) {
        let rate = max(1, bytesPerMinute)
        self.init(freeBytes: freeBytes, writtenPerMinute: rate, neededLaterPerMinute: rate * (galleryCopy ? 2 : 1))
    }

    /// - Parameter recordedMinutes: of the recording in progress: what it has
    ///   written is no longer free, what it needs later still has to fit.
    /// - Returns: infinity when nothing is written here.
    public func minutesLeft(recordedMinutes: Double = 0) -> Double {
        let perMinute = Double(writtenPerMinute + neededLaterPerMinute)
        guard perMinute > 0 else { return .infinity }
        return max(0, (Double(freeBytes - Self.reserve) - recordedMinutes * Double(neededLaterPerMinute)) / perMinute)
    }

    public func level(recordedMinutes: Double = 0) -> Level {
        Self.level(minutes: minutesLeft(recordedMinutes: recordedMinutes))
    }

    static func level(minutes: Double) -> Level {
        if minutes <= Self.stopMinutes { return .stop }
        return minutes <= Self.warningMinutes ? .warning(minutes: Int(minutes)) : .enough
    }

    /// The same, from what a single file has written.
    public func minutesLeft(pendingBytes: Int64) -> Double {
        minutesLeft(recordedMinutes: Double(pendingBytes) / Double(max(1, writtenPerMinute)))
    }

    public func level(pendingBytes: Int64) -> Level {
        level(recordedMinutes: Double(pendingBytes) / Double(max(1, writtenPerMinute)))
    }
}
