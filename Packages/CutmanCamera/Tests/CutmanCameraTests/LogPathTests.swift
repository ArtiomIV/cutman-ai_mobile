import CoreVideo
import Testing

@testable import CutmanCamera

struct LogPathTests {
    private static let colours: [SIMD3<Float>] = [
        [0.15, 0.15, 0.15], [0.3, 0.3, 0.3], [0.488, 0.488, 0.488], [0.8, 0.8, 0.8], [0.55, 0.45, 0.4],
        [0.4, 0.5, 0.52], [0.77, 0.89, 0.69], [0.73, 0.81, 0.93],
    ]

    /// The colour once it is in the 10-bit codes of a frame: next to the edge
    /// of Rec.709 that rounding alone is worth 11 levels of 255.
    static func inCodes(_ log: SIMD3<Float>) -> SIMD3<Float> {
        let light = log.x * 0.2627 + log.y * 0.678 + log.z * 0.0593
        let y = (light * 876).rounded() / 876
        let cb = ((log.z - light) / 1.8814 * 896).rounded() / 896
        let cr = ((log.x - light) / 1.4746 * 896).rounded() / 896
        return SIMD3(y + 1.4746 * cr, y - 0.16455 * cb - 0.57135 * cr, y + 1.8814 * cb)
    }

    /// The picture of the GPU against the formula, coloured lights included.
    @Test(arguments: [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange])
    func theRendererConvertsTheLog(format: OSType) throws {
        let renderer = try LUTRenderer()
        for lut in [nil, BuiltInLUT.contrast.table] {
            try renderer.setLUT(lut, intensity: 0.7)
            for log in Self.colours {
                let source = try logFrame(log, format: format)
                let shown = try renderer.render(source)
                #expect(CVPixelBufferGetPixelFormatType(shown) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
                #expect(
                    CVBufferCopyAttachment(shown, kCVImageBufferColorPrimariesKey, nil) as? String
                        == kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
                if #available(macOS 14.2, iOS 17.2, *) {
                    #expect(CVBufferCopyAttachment(shown, kCVImageBufferLogTransferFunctionKey, nil) == nil)
                }
                let plain = AppleLog.rec709(Self.inCodes(log))
                let wanted = lut.map { plain + ($0.color(for: plain) - plain) * 0.7 } ?? plain
                let difference = abs(try color(of: shown, x: 100, y: 101) - wanted).max() * 255
                #expect(difference <= 4, "\(log): \(difference)")
                let bare = try color(of: try renderer.render(source, withLUT: false), x: 100, y: 101)
                #expect(abs(bare - plain).max() * 255 <= 4)
            }
        }
    }

    @Test func theFileGetsWhatItMust() throws {
        let router = try FrameRouter()
        try router.lut.setLUT(BuiltInLUT.contrast.table)
        let source = try logFrame([0.6, 0.6, 0.6])
        for inVideo in [true, false] {
            router.lutInVideo = inVideo
            var written: CVPixelBuffer?
            let result = router.route(source, isRecording: true, write: { written = $0 }, deliver: { _ in })
            let file = try color(of: try #require(written), x: 10, y: 10)
            let screen = try color(of: try #require(result.screen), x: 10, y: 10)
            #expect((abs(file - screen).max() < 0.001) == inVideo)
            #expect(abs(file - (inVideo ? screen : AppleLog.rec709([0.6, 0.6, 0.6]))).max() < 4.0 / 255)
        }
    }

    /// One of the two pictures of a frame cannot be made: the other one goes
    /// to the file. Neither: nothing, and it is said.
    @Test(arguments: [true, false], [true, false]) func aPictureRatherThanNone(inVideo: Bool, failsWithLUT: Bool) throws {
        let gpu = try LUTRenderer()
        try gpu.setLUT(BuiltInLUT.contrast.table)
        var fails: [Bool] = [failsWithLUT]
        let router = try FrameRouter { frame, withLUT in
            if fails.contains(withLUT) { throw LUTRendererError.failed("test") }
            return try gpu.render(frame, withLUT: withLUT)
        }
        try router.lut.setLUT(BuiltInLUT.contrast.table)
        router.lutInVideo = inVideo
        let source = try logFrame([0.6, 0.6, 0.6])
        var written: CVPixelBuffer?
        func route() -> FrameRouter.Result {
            router.route(source, isRecording: true, write: { written = $0 }, deliver: { _ in })
        }
        // In the video, and only that one fails: the other is not even made.
        #expect(route().renderFailed == (failsWithLUT || !inVideo))
        let plain = AppleLog.rec709([0.6, 0.6, 0.6])
        let isPlain = abs(try color(of: try #require(written), x: 10, y: 10) - plain).max() < 4.0 / 255
        #expect(isPlain == failsWithLUT)
        fails = [true, false]
        #expect(route().renderFailed && written == nil)
    }
}
