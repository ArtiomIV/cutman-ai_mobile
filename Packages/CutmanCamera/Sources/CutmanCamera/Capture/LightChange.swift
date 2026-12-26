/// What the sensor does with the light, whoever decides it. Only what a
/// picture can be brought back from: not the focus, nor what a longer
/// shutter blurs.
struct SensorLight: Sendable, Equatable {
    /// ISO by seconds of shutter: twice as much, twice the light.
    var exposure: Double
    /// Gains of the white balance: red, green, blue. Never `SIMD3<Double>`, here
    /// or elsewhere: Swift 6.2 spoils the memory of an `async` function that
    /// holds one, in the optimized build only (`check-vectors.sh` refuses it).
    var white: SIMD3<Float>
}

/// The PRO comparison: the light it started from, and the one of a frame.
struct LightChange: Sendable, Equatable {
    var start: SensorLight
    /// The one really in force: it follows the slider a little later.
    var now: SensorLight

    /// The most a picture is brightened: three stops. In 8 bit one more turns
    /// the noise of the dark tones into coloured grain. Darkening has no
    /// limit: it only hides noise.
    static let reach: Float = 8
    /// Ten bits.
    static let tenBitReach: Float = 16
    /// Nobody sees less than this: the picture is not touched.
    static let same: Float = 0.01

    /// What the light of the frame is multiplied by, channel by channel, to be
    /// that of the start; all 1 = nothing changed. Beyond `reach` it stays
    /// there, darker than it was. `nil` = a value is not known.
    func gain(isTenBit: Bool) -> SIMD3<Float>? {
        let values = [start, now].flatMap { [Float($0.exposure), $0.white.x, $0.white.y, $0.white.z] }
        guard values.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
        let gain = Float(start.exposure / now.exposure) * (start.white / now.white)
        if gain.max() < 1 + Self.same, gain.min() > 1 - Self.same { return .one }
        // All three channels together, or the colours would turn.
        return gain / max(1, gain.max() / (isTenBit ? Self.tenBitReach : Self.reach))
    }
}
