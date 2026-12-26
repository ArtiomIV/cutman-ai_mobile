import Foundation

/// Numbers and times as the screens write them. In Italian the same on every
/// phone, whatever its region settings (the tests pin the exact strings); in
/// English the decimal sign and the clock are those of the region.
public enum ScreenFormat {
    /// Decimal units like the Files app: `1,8 GB`, `420 MB`, `12 GB`. One
    /// decimal below 10, none above; never rounds up to a bigger figure than
    /// the bytes (`999 999 999` is `999 MB`, not `1,0 GB`).
    public static func bytes(_ count: Int64) -> String { bytes(count, in: .current, locale: .current) }

    static func bytes(_ count: Int64, in language: ScreenLanguage, locale: Locale) -> String {
        let value = max(count, 0)
        let units: [(String, Int64)] = [("TB", 1_000_000_000_000), ("GB", 1_000_000_000), ("MB", 1_000_000), ("kB", 1_000)]
        for (unit, size) in units where value >= size {
            let tenths = value * 10 / size  // floor, in tenths of the unit
            if tenths < 100 {
                return "\(decimal(tenths: Int(tenths), in: language, locale: locale)) \(unit)"
            }
            return "\(tenths / 10) \(unit)"
        }
        // not translated: only in English
        return value == 1 || language == .italian ? "\(value) byte" : "\(value) bytes"
    }

    /// `1,8`, or `2` when there is nothing after the comma.
    public static func decimal(
        tenths: Int, in language: ScreenLanguage = .current, locale: Locale = .current
    ) -> String {
        guard tenths % 10 != 0 else { return "\(tenths / 10)" }
        let sign = language == .italian ? "," : locale.decimalSeparator ?? "."
        return "\(tenths / 10)\(sign)\(tenths % 10)"
    }

    /// `0,45`: always two after the comma.
    public static func decimal(
        hundredths: Int, in language: ScreenLanguage = .current, locale: Locale = .current
    ) -> String {
        let sign = language == .italian ? "," : locale.decimalSeparator ?? "."
        return "\(hundredths / 100)\(sign)\(hundredths % 100 / 10)\(hundredths % 10)"
    }

    /// Rounded down, so a video shows `100 %` only when every byte is
    /// confirmed.
    public static func percent(_ fraction: Double) -> String {
        guard fraction.isFinite else { return percent(whole: 0) }
        return percent(whole: Int((min(max(fraction, 0), 1) * 100).rounded(.down)))
    }

    /// `64 %` in Italian, with a space before the sign; `64%` in English.
    public static func percent(whole: Int, in language: ScreenLanguage = .current) -> String {
        language == .italian ? "\(whole) %" : "\(whole)%"
    }

    /// `1:42` for a countdown; never negative.
    public static func countdown(seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded(.up)))
        let minutes = whole / 60
        let rest = whole % 60
        return rest < 10 ? "\(minutes):0\(rest)" : "\(minutes):\(rest)"
    }

    /// `21:14`, the time of the phone's own clock.
    public static func time(
        _ date: Date, timeZone: TimeZone = .current, in language: ScreenLanguage = .current, locale: Locale = .current
    ) -> String {
        guard language == .italian else {
            var style = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)
            style.timeZone = timeZone
            return date.formatted(style)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let hour = parts.hour ?? 0
        let minute = parts.minute ?? 0
        return "\(hour):" + (minute < 10 ? "0\(minute)" : "\(minute)")
    }
}
