import Foundation

/// iOS locks ISO and shutter together or drives both. When the operator fixes
/// one, or wants no 50 Hz bands, the app drives the other: this is the rule,
/// one step at a time, from how far the picture is from the metered target.
public struct ExposureServo: Sendable, Equatable {
    /// Nearer than this (EV) nothing moves: no pumping.
    static let deadband: Float = 0.08
    /// Part of the error corrected at each step.
    static let gain: Float = 0.5

    public var iso: ManualValue<Float>
    public var shutter: ManualValue<Double>
    /// Allowed shutters, longest first; empty = any.
    public var steps: [Double]
    public var isoRange: ClosedRange<Float>
    public var shutterRange: ClosedRange<Double>

    /// - Returns: `nil` when iOS can do it alone.
    public init?(settings: CameraSettings, format: FormatCapability, fps: Int) {
        let fitted = settings.fitted(to: format, fps: fps)
        let longest = min(format.exposure.upperBound, 1 / Double(fps))
        guard longest >= format.exposure.lowerBound else { return nil }
        iso = fitted.iso
        shutter = fitted.shutter
        isoRange = format.iso
        shutterRange = format.exposure.lowerBound...longest
        let range = shutterRange
        steps =
            settings.antiflicker && fitted.shutter == .auto
            ? Antiflicker50Hz.shutters(fps: fps).filter { range.contains($0) } : []
        if iso == .auto, shutter == .auto, steps.isEmpty { return nil }
    }

    /// - Parameter offset: EV above (+) or below (-) the metered target.
    /// - Returns: the values to set, or `nil` to leave them.
    public func step(iso current: Float, shutter now: Double, offset: Float) -> (iso: Float, shutter: Double)? {
        let settled = abs(offset) < Self.deadband
        let correction = settled ? 0 : -offset * Self.gain
        let light = Double(current) * now * pow(2, Double(correction))
        let next: (iso: Float, shutter: Double)
        switch (iso, shutter) {
        case (.fixed(let iso), .fixed(let shutter)):
            next = (iso, shutter)
        case (.fixed(let iso), .auto):
            // A step of a whole EV would never settle: with a fixed ISO the
            // shutter is free.
            next = (iso, (light / Double(iso)).clamped(to: shutterRange))
        case (.auto, .fixed(let shutter)):
            next = (Float(light / shutter).clamped(to: isoRange), shutter)
        case (.auto, .auto):
            // The longest shutter that still leaves the ISO inside its range;
            // in full light shorter than any step, bands or not.
            let lowest = Double(isoRange.lowerBound)
            let shutter = steps.first { light / $0 >= lowest } ?? (light / lowest).clamped(to: shutterRange)
            next = (Float(light / shutter).clamped(to: isoRange), shutter)
        }
        let same = abs(next.iso - current) < 0.5 && abs(next.shutter / now - 1) < 0.005
        return same ? nil : next
    }
}
