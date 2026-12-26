import Foundation

/// The curve of the «Apple Log Profile White Paper» (Apple, September 2023);
/// its primaries are BT.2020. `WideLight` does the rest of the way to Rec.709.
public enum AppleLog {
    private static let r0 = -0.05641088
    private static let rt = 0.01
    private static let c = 47.28711236
    private static let beta = 0.00964052
    private static let gamma = 0.08550479
    private static let delta = 0.69336945

    /// The light of the scene (0.18 = mid grey, 1 = white paper, up to 12)
    /// from a value of the file (0...1).
    public static func light(_ value: Double) -> Double {
        if value >= c * (rt - r0) * (rt - r0) { return exp2((value - delta) / gamma) - beta }
        return value >= 0 ? (value / c).squareRoot() + r0 : r0
    }

    /// The opposite of `light`.
    public static func value(_ light: Double) -> Double {
        if light >= rt { return gamma * log2(light + beta) + delta }
        return light >= r0 ? c * (light - r0) * (light - r0) : 0
    }

    static let brightest = light(1)

    /// One pixel, without a LUT.
    public static func rec709(_ log: SIMD3<Float>) -> SIMD3<Float> {
        WideLight.rec709(
            SIMD3(light(Double(log.x)), light(Double(log.y)), light(Double(log.z))), brightest: brightest)
    }

    /// `float3 appleLogToLight(float3)`.
    static let shader = """
        static float3 appleLogToLight(float3 v) {
            float3 dark = select(float3(\(r0)), sqrt(max(v, 0.0) / \(c)) + \(r0), v >= 0.0);
            return select(dark, exp2((v - \(delta)) / \(gamma)) - \(beta), v >= \(c * (rt - r0) * (rt - r0)));
        }
        """
}
