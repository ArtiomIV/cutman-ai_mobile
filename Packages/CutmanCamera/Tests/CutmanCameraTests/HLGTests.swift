import CoreVideo
import Foundation
import Testing

@testable import CutmanCamera

struct HLGTests {
    /// Worked out here from the text of the documents, by another way than the
    /// app's: the OETF of ITU-R BT.2100 (light to signal), turned round by
    /// halving.
    private static func signal(_ light: Double) -> Double {
        light <= 1.0 / 12 ? (3 * light).squareRoot() : 0.17883277 * log(12 * light - 0.28466892) + 0.55991073
    }

    private static func light(_ value: Double) -> Double {
        var (low, high) = (0.0, 1.0)
        for _ in 0..<60 { if signal((low + high) / 2) < value { low = (low + high) / 2 } else { high = (low + high) / 2 } }
        return (low + high) / 2 / 0.264965
    }

    /// ITU-R BT.2100: half the signal is 1/12 of the light; BT.2408: 75 % is
    /// white paper, and mid grey is at 38 %.
    @Test func theDocuments() {
        #expect(abs(HLG.light(0.5) * 0.264965 - 1.0 / 12) < 1e-5)
        #expect(abs(HLG.light(0.75) - 1) < 1e-12 && abs(HLG.light(0.38) - 0.18) < 0.003)
        #expect(HLG.light(0) == 0 && HLG.light(-0.1) == 0 && abs(HLG.brightest - 1 / 0.264965) < 1e-4)
        for step in 0...200 {
            let value = Double(step) / 200
            #expect(abs(HLG.light(value) - Self.light(value)) < 2e-4, "\(value)")
        }
    }

    /// Below the knee the curve of ITU-R BT.709 of that light, no more.
    @Test func greysAreExact() {
        for value in stride(from: 0.05, through: 0.6, by: 0.05) {
            let light = Self.light(value)
            let wanted = light < 0.018 ? 4.5 * light : 1.099 * pow(light, 0.45) - 0.099
            #expect(abs(Double(HLG.rec709(SIMD3(repeating: Float(value))).x) - wanted) < 0.001, "\(value)")
        }
        let grey = Double(HLG.rec709([0.38, 0.38, 0.38]).x)
        #expect(abs(grey - 0.409) < 0.01, "mid grey, as in Apple Log: \(grey)")
    }

    /// The primaries of Rec.709 at half light, in BT.2020 (the matrix of ITU-R
    /// BT.2087): they come back as they were.
    @Test(arguments: [
        ([0.6274, 0.0691, 0.0164], [1, 0, 0]), ([0.3293, 0.9195, 0.0880], [0, 1, 0]), ([0.0433, 0.0114, 0.8956], [0, 0, 1]),
    ] as [([Double], [Float])])
    func thePrimaries(wide: [Double], wanted: [Float]) {
        let codes = wide.map { Float(Self.signal($0 * 0.5 * 0.264965)) }
        let seen = HLG.rec709(SIMD3(codes[0], codes[1], codes[2]))
        #expect(abs(seen - SIMD3(wanted[0], wanted[1], wanted[2]) * 0.7055).max() < 0.004, "\(seen)")
    }

    @Test func theLightsAreNotCut() {
        var last: Float = -1
        for step in 0...200 {
            let now = HLG.rec709(SIMD3(repeating: Float(step) / 200)).x
            #expect(now >= last && now <= 1)
            last = now
        }
        #expect(abs(last - 1) < 1e-6)
        let paper = HLG.rec709([0.75, 0.75, 0.75]).x
        #expect((0.85...0.95).contains(paper), "white paper is under white: \(paper)")
    }

    private static let colours: [SIMD3<Float>] = [
        [0.05, 0.05, 0.05], [0.38, 0.38, 0.38], [0.75, 0.75, 0.75], [0.95, 0.95, 0.95], [0.55, 0.45, 0.4],
        [0.4, 0.5, 0.52], [0.7, 0.86, 0.66], [0.73, 0.81, 0.93],
    ]

    /// The picture of the GPU against the formula, with and without a LUT.
    @Test(arguments: [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange])
    func theRendererConvertsIt(format: OSType) throws {
        let renderer = try LUTRenderer()
        for lut in [nil, BuiltInLUT.contrast.table] {
            try renderer.setLUT(lut, intensity: 0.7)
            for colour in Self.colours {
                let shown = try renderer.render(try hlgFrame(colour, format: format))
                #expect(CVPixelBufferGetPixelFormatType(shown) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
                #expect(
                    CVBufferCopyAttachment(shown, kCVImageBufferTransferFunctionKey, nil) as? String
                        == kCVImageBufferTransferFunction_ITU_R_709_2 as String)
                let plain = HLG.rec709(LogPathTests.inCodes(colour))
                let wanted = lut.map { plain + ($0.color(for: plain) - plain) * 0.7 } ?? plain
                let difference = abs(try color(of: shown, x: 100, y: 101) - wanted).max() * 255
                #expect(difference <= 4, "\(colour): \(difference)")
            }
        }
    }

    /// The frame says which of the two it is; 10 bit without a word is a Log,
    /// as before.
    @Test func whichCurve() throws {
        #expect(CameraCurve(try frame([0.5, 0.5, 0.5])) == .rec709)
        #expect(CameraCurve(try logFrame([0.5, 0.5, 0.5])) == .appleLog)
        #expect(CameraCurve(try hlgFrame([0.5, 0.5, 0.5])) == .hlg)
    }

    /// The Standard with the LUT; the frame of the HDR file is not touched.
    @Test func theFileOfTheRegia() throws {
        let router = try FrameRouter()
        try router.lut.setLUT(BuiltInLUT.contrast.table)
        let source = try hlgFrame([0.6, 0.6, 0.6])
        let before = try bytes(of: source)
        for inVideo in [true, false] {
            router.lutInVideo = inVideo
            var written: CVPixelBuffer?
            let result = router.route(source, isRecording: true, write: { written = $0 }, deliver: { _ in })
            let file = try color(of: try #require(written), x: 10, y: 10)
            let screen = try color(of: try #require(result.screen), x: 10, y: 10)
            #expect((abs(file - screen).max() < 0.001) == inVideo && !result.renderFailed)
        }
        #expect(try bytes(of: source) == before)
    }
}
