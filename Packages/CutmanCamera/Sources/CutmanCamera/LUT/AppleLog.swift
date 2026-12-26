import Foundation

/// From Apple Log to the Rec.709 of the screen and of the Standard file.
///
/// The curve is the one of the «Apple Log Profile White Paper» (Apple,
/// September 2023); its primaries are BT.2020. Then the matrix of ITU-R
/// BT.2087 and the curve of ITU-R BT.709. What is brighter than Rec.709 can
/// show is bent under white, from `knee` up: that part is our choice, no
/// document gives it.
public enum AppleLog {
    private static let r0 = -0.05641088
    private static let rt = 0.01
    private static let c = 47.28711236
    private static let beta = 0.00964052
    private static let gamma = 0.08550479
    private static let delta = 0.69336945

    /// Up to here the conversion is exact.
    static let knee = 0.8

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

    /// One pixel, without a LUT.
    public static func rec709(_ log: SIMD3<Float>) -> SIMD3<Float> {
        let wide = SIMD3(light(Double(log.x)), light(Double(log.y)), light(Double(log.z)))
        let narrow = SIMD3(
            1.6605 * wide.x - 0.5876 * wide.y - 0.0728 * wide.z,
            -0.1246 * wide.x + 1.1329 * wide.y - 0.0083 * wide.z,
            -0.0182 * wide.x - 0.1006 * wide.y + 1.1187 * wide.z)
        return SIMD3(Float(shown(narrow.x)), Float(shown(narrow.y)), Float(shown(narrow.z)))
    }

    /// The brightest light of the format, in the measure of `over`.
    private static let top = (curve709(light(1)) - knee) / (1 - knee)

    private static func curve709(_ light: Double) -> Double {
        light < 0.018 ? 4.5 * max(0, light) : 1.099 * pow(light, 0.45) - 0.099
    }

    private static func shown(_ light: Double) -> Double {
        let value = curve709(light)
        guard value > knee else { return value }
        // Slope 1 at the knee, 1 at the brightest light of the format.
        let over = (value - knee) / (1 - knee)
        return min(1, knee + (1 - knee) * over * (1 + over / (top * top)) / (1 + over))
    }

    /// The same for the GPU: `float3 appleLogToRec709(float3)`, before a kernel;
    /// its two halves apart for who changes the light in between.
    /// Not a table: near the edge of Rec.709, in coloured lights, the 65 points
    /// a table may have are wrong by up to 32 levels of 255.
    static let shader = """
        static float3 appleLogToLight(float3 v) {
            float3 dark = select(float3(\(r0)), sqrt(max(v, 0.0) / \(c)) + \(r0), v >= 0.0);
            return select(dark, exp2((v - \(delta)) / \(gamma)) - \(beta), v >= \(c * (rt - r0) * (rt - r0)));
        }
        static float3 wideLightToRec709(float3 wide) {
            float3 light = max(float3(
                dot(wide, float3(1.6605, -0.5876, -0.0728)), dot(wide, float3(-0.1246, 1.1329, -0.0083)),
                dot(wide, float3(-0.0182, -0.1006, 1.1187))), 0.0);
            float3 value = select(1.099 * pow(light, 0.45) - 0.099, 4.5 * light, light < 0.018);
            float3 over = (value - \(knee)) / \(1 - knee);
            float3 bent = \(knee) + \(1 - knee) * over * (1.0 + over / \(top * top)) / (1.0 + over);
            return min(select(value, bent, value > \(knee)), 1.0);
        }
        static float3 appleLogToRec709(float3 v) { return wideLightToRec709(appleLogToLight(v)); }
        """
}
