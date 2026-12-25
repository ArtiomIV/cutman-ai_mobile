import Foundation

/// What the sliders of the PRO panel can do with the format in use. Positions
/// go from 0 (left) to 1 (right).
public struct ManualLimits: Sendable, Equatable {
    public var iso: ISOScale
    public var shutter: ShutterScale
    /// Lens position, 0 (near) to 1 (far).
    public var focus = LinearScale(range: 0...1, step: 0.01)
    public var kelvin = LinearScale(range: WhiteBalance.kelvins, step: 50)
    public var tint = LinearScale(range: WhiteBalance.tints, step: 1)
    public var antiflicker: AntiflickerState

    public init(settings: CameraSettings, format: FormatCapability, fps: Int) {
        iso = ISOScale(range: format.iso)
        let allowed = Antiflicker50Hz.shutters(fps: fps, in: format.exposure)
        if !settings.antiflicker {
            antiflicker = .off
        } else if allowed.isEmpty {
            antiflicker = .tooFast(fps: fps)
        } else if settings.iso != .auto, settings.shutter == .auto {
            antiflicker = .notWithFixedISO
        } else {
            antiflicker = .limits(allowed)
        }
        shutter =
            settings.antiflicker && !allowed.isEmpty
            ? ShutterScale(stops: allowed) : ShutterScale(range: format.exposure, fps: fps)
    }
}

/// What «Antisfarfallio 50 Hz» does now.
public enum AntiflickerState: Sendable, Equatable {
    case off
    /// Only these shutters, in seconds, longest first.
    case limits([Double])
    /// The frame is shorter than a pulse of the lights: any shutter is free.
    case tooFast(fps: Int)
    /// With the ISO fixed only the shutter is left to follow the light: on
    /// «Auto» it takes any value, and bands may show.
    case notWithFixedISO

    /// The reason, for the operator; `nil` = nothing to say.
    public var text: String? {
        switch self {
        case .off: nil
        case .limits(let shutters):
            shutters.count > 1
                ? String(localized: "Antisfarfallio: solo tempi 1/50 e 1/100.")
                : String(
                    localized:
                        String(localized: "Antisfarfallio: con questi FPS solo tempo \(shutters.first.map { CameraSettings.text(shutter: $0) } ?? "")."))
        case .tooFast(let fps): String(localized: "A \(String(fps)) fps l'antisfarfallio non è possibile: le luci possono lampeggiare.")
        case .notWithFixedISO: String(localized: "Con ISO fisso e tempo Auto le luci possono lampeggiare: fissa il tempo a 1/50 o 1/100.")
        }
    }
}

extension Antiflicker50Hz {
    /// Those the sensor can do too.
    static func shutters(fps: Int, in range: ClosedRange<Double>) -> [Double] {
        shutters(fps: fps).filter { range.contains($0) }
    }
}

/// Logarithmic: every doubling of the ISO takes the same room.
public struct ISOScale: Sendable, Equatable {
    public let range: ClosedRange<Float>

    public init(range: ClosedRange<Float>) {
        self.range = range
    }

    public func position(of iso: Float) -> Double {
        LogScale.position(of: Double(iso), in: Double(range.lowerBound)...Double(range.upperBound))
    }

    /// Round numbers in between (640, 1250, 1600), the limits as they are.
    public func value(at position: Double) -> Float {
        guard position > 0 else { return range.lowerBound }
        guard position < 1 else { return range.upperBound }
        let exact = LogScale.value(at: position, in: Double(range.lowerBound)...Double(range.upperBound))
        return rounded(Float(exact))
    }

    public func rounded(_ iso: Float) -> Float {
        let step: Float = iso < 100 ? 1 : iso < 1000 ? 10 : 50
        return ((iso / step).rounded() * step).clamped(to: range)
    }
}

/// The shutters a photographer knows, from the longest the frame allows.
public struct ShutterScale: Sendable, Equatable {
    static let usual = [25, 30, 50, 60, 100, 125, 200, 250, 500, 1000, 2000, 4000, 8000].map { 1.0 / Double($0) }

    /// Seconds, longest first; never empty. One only: there is nothing to
    /// slide.
    public let stops: [Double]

    init(stops: [Double]) {
        self.stops = stops
    }

    public init(range: ClosedRange<Double>, fps: Int) {
        // A hair of tolerance: 1/30 is the whole frame at 30 fps.
        let longest = min(range.upperBound, 1 / Double(fps)) + 1e-9
        let usable = Self.usual.filter { range.lowerBound <= $0 && $0 <= longest }
        stops = usable.isEmpty ? [min(range.upperBound, max(range.lowerBound, 1 / Double(fps)))] : usable
    }

    public func position(of shutter: Double) -> Double {
        guard let first = stops.first, let last = stops.last, first > last, shutter > 0 else { return 0 }
        return 1 - LogScale.position(of: shutter, in: last...first)
    }

    /// The stop nearest to a finger.
    public func value(at position: Double) -> Double {
        guard let first = stops.first, let last = stops.last, first > last else { return stops.first ?? 0 }
        return nearest(to: LogScale.value(at: 1 - position.clamped(to: 0...1), in: last...first))
    }

    public func nearest(to shutter: Double) -> Double {
        Self.nearest(to: shutter, among: stops) ?? shutter
    }

    static func nearest(to shutter: Double, among stops: [Double]) -> Double? {
        guard shutter > 0 else { return stops.last }
        return stops.min { abs(log2($0 / shutter)) < abs(log2($1 / shutter)) }
    }
}

public struct LinearScale: Sendable, Equatable {
    public let range: ClosedRange<Double>
    public let step: Double

    public func position(of value: Double) -> Double {
        ((value - range.lowerBound) / (range.upperBound - range.lowerBound)).clamped(to: 0...1)
    }

    public func value(at position: Double) -> Double {
        rounded(range.lowerBound + position.clamped(to: 0...1) * (range.upperBound - range.lowerBound))
    }

    public func rounded(_ value: Double) -> Double { ((value / step).rounded() * step).clamped(to: range) }
}

private enum LogScale {
    static func position(of value: Double, in range: ClosedRange<Double>) -> Double {
        guard value > 0, range.lowerBound > 0, range.upperBound > range.lowerBound else { return 0 }
        return (log2(value / range.lowerBound) / log2(range.upperBound / range.lowerBound)).clamped(to: 0...1)
    }

    static func value(at position: Double, in range: ClosedRange<Double>) -> Double {
        range.lowerBound * pow(range.upperBound / range.lowerBound, position.clamped(to: 0...1))
    }
}
