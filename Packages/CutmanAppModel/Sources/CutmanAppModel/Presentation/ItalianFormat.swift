import Foundation

/// Numbers as the Italian screens write them, the same on every phone
/// whatever its region settings (the tests pin the exact strings).
public enum ItalianFormat {
    /// Decimal units like the Files app: `1,8 GB`, `420 MB`, `12 GB`. One
    /// decimal below 10, none above; never rounds up to a bigger figure than
    /// the bytes (`999 999 999` is `999 MB`, not `1,0 GB`).
    public static func bytes(_ count: Int64) -> String {
        let value = max(count, 0)
        let units: [(String, Int64)] = [("TB", 1_000_000_000_000), ("GB", 1_000_000_000), ("MB", 1_000_000), ("kB", 1_000)]
        for (unit, size) in units where value >= size {
            let tenths = value * 10 / size  // floor, in tenths of the unit
            if tenths < 100 {
                let whole = tenths / 10
                let decimal = tenths % 10
                return decimal == 0 ? "\(whole) \(unit)" : "\(whole),\(decimal) \(unit)"
            }
            return "\(tenths / 10) \(unit)"
        }
        return value == 1 ? "1 byte" : "\(value) byte"
    }

    /// `64 %` (Italian puts a space before the sign). Rounded down, so a video
    /// shows `100 %` only when every byte is confirmed.
    public static func percent(_ fraction: Double) -> String {
        guard fraction.isFinite else { return "0 %" }
        let clamped = min(max(fraction, 0), 1)
        return "\(Int((clamped * 100).rounded(.down))) %"
    }

    /// `1:42` for a countdown; never negative.
    public static func countdown(seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded(.up)))
        let minutes = whole / 60
        let rest = whole % 60
        return rest < 10 ? "\(minutes):0\(rest)" : "\(minutes):\(rest)"
    }

    /// `1 video`, `3 video`: Italian «video» does not change in the plural;
    /// other nouns pass both forms.
    public static func count(_ n: Int, _ singular: String, _ plural: String) -> String {
        "\(n) \(n == 1 ? singular : plural)"
    }

    /// `21:14`, the time of the phone's own clock.
    public static func time(_ date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let hour = parts.hour ?? 0
        let minute = parts.minute ?? 0
        return "\(hour):" + (minute < 10 ? "0\(minute)" : "\(minute)")
    }
}
