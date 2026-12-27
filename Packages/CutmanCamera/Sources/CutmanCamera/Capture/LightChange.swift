import Foundation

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

/// The light of each frame while the PRO panel compares.
///
/// The camera says at once the ISO just set, but the frames arrive later, the
/// stabilized ones much later: with the values of the camera the left half got
/// a correction meant for a frame still to come, and changed with the slider.
/// So ISO and shutter are those iOS writes on the frame itself. The white is
/// not written there: it stays the camera's.
struct LightWatch: Sendable {
    /// Of the first frame watched: the change comes after it.
    private(set) var start: SensorLight?
    private(set) var now: SensorLight?
    /// Decided by the first frame. The two are never mixed: a ratio between
    /// them would be a jump.
    private(set) var readsFrames = false
    /// Most times a frame and the camera did not agree, for the diary.
    private(set) var widestGap = 1.0

    /// - Parameters:
    ///   - exposure: of the frame (`exposure(exif:)`), `nil` = not written.
    ///   - camera: what the camera says now.
    mutating func see(exposure: Double?, camera: SensorLight) -> LightChange {
        if start == nil { readsFrames = exposure != nil }
        var light = camera
        if readsFrames { light.exposure = exposure ?? now?.exposure ?? camera.exposure }
        if let exposure, exposure > 0, camera.exposure > 0 {
            widestGap = max(widestGap, exposure / camera.exposure, camera.exposure / exposure)
        }
        now = light
        let start = start ?? light
        self.start = start
        return LightChange(start: start, now: light)
    }

    /// One line: «compare: light of the frames, gap 1.8x, left/right -1: 41/60 0: 40/41».
    func report(_ measured: [Int: SIMD2<Float>]) -> String {
        let halves = measured.sorted { $0.key < $1.key }.map { stops, seen in
            "\(stops): \(Int((seen.x * 100).rounded()))/\(Int((seen.y * 100).rounded()))"
        }
        let gap = String(format: "%.1f", widestGap)
        return "compare: light of the \(readsFrames ? "frames" : "camera"), gap \(gap)x, "
            + "left/right by stops \(halves.joined(separator: " "))"
    }

    /// ISO by seconds, from the Exif values iOS attaches to a frame.
    static func exposure(exif: [String: Any]?) -> Double? {
        guard let exif, let seconds = (exif["ExposureTime"] as? NSNumber)?.doubleValue,
            let iso = (exif["ISOSpeedRatings"] as? [NSNumber])?.first?.doubleValue,
            seconds.isFinite, seconds > 0, iso.isFinite, iso > 0
        else { return nil }
        return iso * seconds
    }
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
