import Foundation

/// The curve of the HDR of iPhone: HLG of ITU-R BT.2100, in the primaries of
/// BT.2020. The light is the one of the scene, before the gamma of any screen.
/// White paper is at 75 % of the signal (ITU-R BT.2408), so that mid grey
/// falls at its 38 %.
enum HLG {
    private static let a = 0.17883277
    private static let b = 1 - 4 * a
    private static let c = 0.5 - a * log(4 * a)

    /// From 0...1 to 0...1: the inverse OETF, as the document writes it.
    private static func scene(_ value: Double) -> Double {
        value <= 0.5 ? max(0, value) * max(0, value) / 3 : (exp((value - c) / a) + b) / 12
    }

    private static let paper = scene(0.75)
    static let brightest = light(1)

    /// 0.18 = mid grey, 1 = white paper, up to 3.8.
    static func light(_ value: Double) -> Double { scene(value) / paper }

    /// One pixel, without a LUT.
    static func rec709(_ frame: SIMD3<Float>) -> SIMD3<Float> {
        WideLight.rec709(
            SIMD3(light(Double(frame.x)), light(Double(frame.y)), light(Double(frame.z))), brightest: brightest)
    }

    /// `float3 hlgToLight(float3)`.
    static let shader = """
        static float3 hlgToLight(float3 v) {
            float3 bright = (exp((v - \(c)) / \(a)) + \(b)) / 12.0;
            return select(bright, v * v / 3.0, v <= 0.5) / \(paper);
        }
        """
}
