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
    /// The shutters of one tap, longest first: those of the lights, then the
    /// usual faster ones.
    public var quickShutters: [QuickShutter]
    /// Where the shutters without bands are on the slider, 0 (left) to 1.
    public var safeShutterMarks: [Double]

    public init(settings: CameraSettings, format: FormatCapability, fps: Int) {
        let lights = settings.antiflicker
        let scale = ShutterScale(range: format.exposure, fps: fps)
        iso = ISOScale(range: format.iso)
        shutter = scale
        antiflicker = AntiflickerState(settings: settings, format: format, fps: fps)
        let mains = lights.mains ?? 50
        quickShutters = [mains, 2 * mains, 250, 500, 1000].map { 1 / Double($0) }
            .filter(scale.stops.contains)
            .map { QuickShutter(seconds: $0, isSafe: lights.isSafe($0, fps: fps)) }
        safeShutterMarks = scale.stops.filter { lights.isSafe($0, fps: fps) }.compactMap(scale.mark(of:))
    }
}

/// A shutter to choose with one tap.
public struct QuickShutter: Sendable, Equatable, Identifiable {
    public let seconds: Double
    /// No bands with the chosen lights; never with the antiflicker off.
    public let isSafe: Bool

    public var id: Double { seconds }
    /// «1/100»
    public var text: String { CameraSettings.text(shutter: seconds) }
}

/// What «Antisfarfallio» does now.
public enum AntiflickerState: Sendable, Equatable {
    case off
    /// «Auto» chooses among these, in seconds, longest first.
    case automatic([Double])
    /// By hand, and without bands.
    case safe
    /// By hand: used as it is, but bands may show.
    case mayFlicker(shutter: Double, mains: Int)
    /// The frame is shorter than a pulse of the lights: «Auto» is free.
    case tooFast(fps: Int)
    /// With the ISO fixed only the shutter is left to follow the light: on
    /// «Auto» it takes any value, and bands may show. These would not.
    case notWithFixedISO([Double])

    init(settings: CameraSettings, format: FormatCapability, fps: Int) {
        let lights = settings.antiflicker
        guard let mains = lights.mains else {
            self = .off
            return
        }
        // As the camera uses it, not as it was chosen.
        if let shutter = settings.fitted(to: format, fps: fps).shutter.value {
            self = lights.isSafe(shutter, fps: fps) ? .safe : .mayFlicker(shutter: shutter, mains: mains)
            return
        }
        let allowed = lights.automaticShutters(fps: fps, in: format.exposure)
        if allowed.isEmpty {
            self = .tooFast(fps: fps)
        } else {
            self = settings.iso == .auto ? .automatic(allowed) : .notWithFixedISO(allowed)
        }
    }

    /// The reason, for the operator; `nil` = nothing to say.
    public var text: String? {
        switch self {
        case .off, .safe: return nil
        case .automatic(let shutters):
            let (longest, shortest) = Self.ends(shutters)
            return longest == shortest
                ? String(localized: "Antisfarfallio: con questi FPS su Auto usa solo \(longest).")
                : String(localized: "Antisfarfallio: su Auto usa \(longest) e \(shortest).")
        case .mayFlicker(let shutter, let mains):
            return String(localized: "\(CameraSettings.text(shutter: shutter)) può lampeggiare con le luci a \(String(mains)) Hz")
        case .tooFast(let fps):
            return String(localized: "A \(String(fps)) fps l'antisfarfallio non è possibile: le luci possono lampeggiare.")
        case .notWithFixedISO(let shutters):
            let (longest, shortest) = Self.ends(shutters)
            return longest == shortest
                ? String(localized: "Con ISO fisso e tempo Auto le luci possono lampeggiare: fissa il tempo a \(longest).")
                : String(localized: "Con ISO fisso e tempo Auto le luci possono lampeggiare: fissa il tempo a \(longest) o \(shortest).")
        }
    }

    private static func ends(_ shutters: [Double]) -> (String, String) {
        (CameraSettings.text(shutter: shutters.first ?? 0), CameraSettings.text(shutter: shutters.last ?? 0))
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
    /// By thirds of a stop, and what the lights at 50 and 60 Hz want.
    static let usual = [
        25, 30, 40, 50, 60, 80, 100, 120, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000, 1250, 1600, 2000, 2500, 3200,
        4000, 5000, 6400, 8000,
    ].map { 1.0 / Double($0) }

    /// Seconds, longest first; never empty. One only: there is nothing to
    /// slide.
    public let stops: [Double]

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
        guard shutter > 0 else { return stops.last ?? shutter }
        return stops.min { abs(log2($0 / shutter)) < abs(log2($1 / shutter)) } ?? shutter
    }

    /// Where a stop is on the slider, which gives every stop the same room;
    /// `nil` when it is not one of them.
    func mark(of stop: Double) -> Double? {
        stops.firstIndex(of: stop).map { Double($0) / Double(max(1, stops.count - 1)) }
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
