import CoreVideo
import Foundation

/// From the light of a 10 bit frame, in the primaries of BT.2020, to the
/// Rec.709 of the screen and of the Standard file: the matrix of ITU-R BT.2087,
/// then the curve of ITU-R BT.709. What is brighter than Rec.709 can show is
/// bent under white, from `knee` up: that part is our choice, no document
/// gives it. In 1 there is white paper, in 0.18 mid grey.
enum WideLight {
    /// Up to here the conversion is exact.
    static let knee = 0.8

    /// One pixel, without a LUT.
    /// - Parameter brightest: the most the curve of the frame can say: white.
    static func rec709(_ wide: SIMD3<Double>, brightest: Double) -> SIMD3<Float> {
        let narrow = SIMD3(
            1.6605 * wide.x - 0.5876 * wide.y - 0.0728 * wide.z,
            -0.1246 * wide.x + 1.1329 * wide.y - 0.0083 * wide.z,
            -0.0182 * wide.x - 0.1006 * wide.y + 1.1187 * wide.z)
        let top = top(brightest)
        return SIMD3(Float(shown(narrow.x, top)), Float(shown(narrow.y, top)), Float(shown(narrow.z, top)))
    }

    /// The brightest light, in the measure of `over`.
    static func top(_ brightest: Double) -> Double { (curve709(brightest) - knee) / (1 - knee) }

    private static func curve709(_ light: Double) -> Double {
        light < 0.018 ? 4.5 * max(0, light) : 1.099 * pow(light, 0.45) - 0.099
    }

    private static func shown(_ light: Double, _ top: Double) -> Double {
        let value = curve709(light)
        guard value > knee else { return value }
        // Slope 1 at the knee, 1 at the brightest light.
        let over = (value - knee) / (1 - knee)
        return min(1, knee + (1 - knee) * over * (1 + over / (top * top)) / (1 + over))
    }

    /// The same for the GPU, before a kernel, with the curves of the frames:
    /// `cameraToLight` and `lightToRec709` apart for who changes the light in
    /// between. Not a table: near the edge of Rec.709, in coloured lights, the
    /// 65 points a table may have are wrong by up to 32 levels of 255.
    static let shader = """
        \(AppleLog.shader)
        \(HLG.shader)
        static float3 cameraToLight(float3 v, uint curve) {
            return curve == \(CameraCurve.hlg.rawValue) ? hlgToLight(v) : appleLogToLight(v);
        }
        static float3 lightToRec709(float3 wide, uint curve) {
            float3 light = max(float3(
                dot(wide, float3(1.6605, -0.5876, -0.0728)), dot(wide, float3(-0.1246, 1.1329, -0.0083)),
                dot(wide, float3(-0.0182, -0.1006, 1.1187))), 0.0);
            float3 value = select(1.099 * pow(light, 0.45) - 0.099, 4.5 * light, light < 0.018);
            float3 over = (value - \(knee)) / \(1 - knee);
            float top = curve == \(CameraCurve.hlg.rawValue) ? \(top(HLG.brightest)) : \(top(AppleLog.brightest));
            float3 bent = \(knee) + \(1 - knee) * over * (1.0 + over / (top * top)) / (1.0 + over);
            return min(select(value, bent, value > \(knee)), 1.0);
        }
        static float3 cameraToRec709(float3 v, uint curve) { return lightToRec709(cameraToLight(v, curve), curve); }
        """
}

/// What the codes of a frame mean, as the camera gives it.
enum CameraCurve: UInt32 {
    /// 8 bit: nothing to convert.
    case rec709 = 0
    case appleLog = 1
    case hlg = 2

    /// The camera gives 10 bit only for these two, and says which.
    init(_ frame: CVPixelBuffer) {
        guard Self.isTenBit(frame) else {
            self = .rec709
            return
        }
        let transfer = CVBufferCopyAttachment(frame, kCVImageBufferTransferFunctionKey, nil) as? String
        self = transfer == kCVImageBufferTransferFunction_ITU_R_2100_HLG as String ? .hlg : .appleLog
    }

    static func isTenBit(_ frame: CVPixelBuffer) -> Bool { isTenBit(CVPixelBufferGetPixelFormatType(frame)) }

    static func isTenBit(_ pixels: OSType) -> Bool {
        [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange]
            .contains(pixels)
    }
}
