/// What the sensor does with the light, whoever decides it. Only what a
/// picture can be brought back from: not the focus, nor what a longer
/// shutter blurs.
struct SensorLight: Sendable, Equatable {
    /// ISO by seconds of shutter: twice as much, twice the light.
    var exposure: Double
    /// Gains of the white balance: red, green, blue.
    var white: SIMD3<Double>
}

/// The PRO comparison: the light it started from, and the one of a frame.
struct LightChange: Sendable, Equatable {
    var start: SensorLight
    /// The one really in force: it follows the slider a little later.
    var now: SensorLight

    /// How far a picture can be brought back, both ways. In 8 bit more than
    /// this makes steps in the dark, or greys where everything is burnt.
    static let reach = 4.0
    /// Ten bits, and light above white.
    static let logReach = 8.0
    /// Nobody sees less than this: the picture is not touched.
    static let same = 0.01

    /// What the light of the frame is multiplied by, channel by channel, to be
    /// that of the start; all 1 = nothing changed. `nil` = no honest picture:
    /// a value is not known, or is too far.
    func gain(isLog: Bool) -> SIMD3<Float>? {
        let values = [start, now].flatMap { [$0.exposure, $0.white.x, $0.white.y, $0.white.z] }
        guard values.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        let gain = start.exposure / now.exposure * (start.white / now.white)
        let reach = isLog ? Self.logReach : Self.reach
        guard gain.max() <= reach, gain.min() >= 1 / reach else { return nil }
        if gain.max() < 1 + Self.same, gain.min() > 1 - Self.same { return .one }
        return SIMD3<Float>(gain)
    }
}
