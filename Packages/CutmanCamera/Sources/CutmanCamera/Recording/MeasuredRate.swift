import Foundation

/// What a finished file may say of the next ones. Too low a rate is the
/// dangerous side: the operator is promised minutes he does not have.
enum MeasuredRate {
    /// The encoder needs a few seconds to settle, and a take of a moment is
    /// often of the floor.
    static let minSeconds = 30.0

    /// Against the nominal rate. Apple's own numbers for an ordinary HEVC
    /// video are 0.85 to 1.2 times ours (170 MB a minute for 4K 30, 60 for
    /// 1080p 30): a measure below half is a dark or still picture, and the next
    /// take may be an ordinary one. At worst the minutes shown are then about
    /// the double of the true ones, and they are counted again from the free
    /// space at every second. Above four times it would only forbid to record.
    static func bounded(_ measured: Int64?, nominal: Int64) -> Int64 {
        guard let measured else { return nominal }
        return min(max(measured, nominal / 2), nominal * 4)
    }

    /// `nil` = it says nothing: too short, or many of its pictures are missing.
    static func bytesPerMinute(_ file: RecordedFile, fps: Int) -> Int64? {
        guard file.seconds >= minSeconds, Double(file.frames) >= file.seconds * Double(fps) * 0.9 else { return nil }
        return Int64(Double(file.bytes) / file.seconds * 60)
    }
}
