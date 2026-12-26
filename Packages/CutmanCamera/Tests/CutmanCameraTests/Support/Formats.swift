import CoreVideo

@testable import CutmanCamera

extension FileFormat {
    /// One of every codec, kind and colour, and the three ready ones.
    static let every: [FileFormat] =
        [.standard, .log, .logProRes, FileFormat(.h264, .rec709, megabits: 30)]
        + VideoColour.allCases.map { FileFormat(.hevc, $0, megabits: 40) }
        + VideoColour.allCases.flatMap { colour in
            ProResKind.allCases.map { FileFormat(.proRes($0), colour) }.filter { $0 != .logProRes }
        }
    static let hdr = FileFormat(.hevc, .hdr)
    static let h264 = FileFormat(.h264, .rec709, megabits: 30)
}

extension SaveConditions {
    /// A phone of 128 GB in 4K 30: ProRes only on a drive.
    init(regia: RegiaUse, hasLog: Bool, hasDrives: Bool) {
        self.init(regia: regia, colours: hasLog ? Set(VideoColour.allCases) : [.rec709], hasDrives: hasDrives)
    }
}

extension TakeStorage {
    func conditions(regia: RegiaUse, hasLog: Bool) -> SaveConditions {
        SaveConditions(regia: regia, hasLog: hasLog, hasDrives: isSupported)
    }
}

/// A frame of one colour in HLG, as the camera gives it: the codes of a Log,
/// another curve.
func hlgFrame(
    _ rgb: SIMD3<Float>, width: Int = 640, height: Int = 360,
    format: OSType = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
) throws -> CVPixelBuffer {
    let buffer = try logFrame(rgb, width: width, height: height, format: format)
    CVBufferRemoveAllAttachments(buffer)
    for (key, value) in [
        (kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_2020),
        (kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_2100_HLG),
        (kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020),
    ] { CVBufferSetAttachment(buffer, key, value, .shouldPropagate) }
    return buffer
}
