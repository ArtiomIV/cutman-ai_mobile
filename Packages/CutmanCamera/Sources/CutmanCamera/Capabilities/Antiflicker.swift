import Foundation

/// The mains of the hall: its lights pulse twice in each cycle, and a shutter
/// of a whole number of pulses shows no bands.
public enum Antiflicker: Sendable, Equatable, CaseIterable {
    case off, hz50, hz60

    /// Cycles a second; `nil` = off.
    public var mains: Int? {
        switch self {
        case .off: nil
        case .hz50: 50
        case .hz60: 60
        }
    }

    /// «50 Hz», «60 Hz»; `nil` = off, nothing to say.
    public var text: String? { mains.map { "\($0) Hz" } }

    /// Every shutter without bands that fits in the frame and in the sensor.
    /// The rule of the lights is only here.
    /// - Returns: seconds, longest first; empty when off, or when the frame is
    ///   shorter than a pulse (50 Hz at 120 fps).
    public func safeShutters(fps: Int, in range: ClosedRange<Double> = 0...1) -> [Double] {
        guard let mains, fps > 0 else { return [] }
        let pulses = Double(2 * mains)
        // A hair of tolerance: 1/60 is the whole frame at 60 fps.
        let longest = min(range.upperBound, 1 / Double(fps)) + 1e-9
        let count = Int((longest * pulses).rounded(.down))
        guard count > 0 else { return [] }
        return (1...count).reversed().map { Double($0) / pulses }.filter { range.lowerBound <= $0 }
    }

    /// Those «Auto» uses: one pulse or two, a longer one blurs the punches.
    func automaticShutters(fps: Int, in range: ClosedRange<Double>) -> [Double] {
        guard let mains else { return [] }
        return safeShutters(fps: fps, in: range).filter { $0 <= 1 / Double(mains) + 1e-9 }
    }

    /// `false` when off too: nothing is known of the lights.
    public func isSafe(_ shutter: Double, fps: Int) -> Bool {
        safeShutters(fps: fps).contains { abs($0 - shutter) < 1e-6 }
    }
}

/// Written as `false`, `true` (50 Hz) or `60`: the versions with only a switch
/// wrote the first two, and read `60` as their default, on.
extension Antiflicker: Codable {
    public init(from decoder: any Decoder) throws {
        let saved = try decoder.singleValueContainer()
        if let isOn = try? saved.decode(Bool.self) {
            self = isOn ? .hz50 : .off
            return
        }
        let mains = try saved.decode(Int.self)
        guard let known = Self.allCases.first(where: { $0.mains == mains }) else {
            throw DecodingError.dataCorruptedError(in: saved, debugDescription: "mains \(mains)")
        }
        self = known
    }

    public func encode(to encoder: any Encoder) throws {
        var saved = encoder.singleValueContainer()
        switch self {
        case .off: try saved.encode(false)
        case .hz50: try saved.encode(true)
        case .hz60: try saved.encode(60)
        }
    }
}
