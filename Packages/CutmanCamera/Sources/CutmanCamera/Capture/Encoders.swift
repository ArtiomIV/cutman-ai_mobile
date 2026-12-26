import AVFoundation
import VideoToolbox

/// The codecs this iPhone writes: asked of iOS, never of a list of models.
enum Encoders {
    /// Takes a moment: not on the main actor.
    static func families() -> Set<CodecFamily> {
        // Every iPhone of the app has HEVC: without it there is no Standard.
        Set([CodecFamily.h264, .proRes].filter(works)).union([.hevc])
    }

    private static func works(_ family: CodecFamily) -> Bool {
        let (type, codec): (CMVideoCodecType, VideoCodec) =
            family == .proRes ? (ProResKind.hq.type, .proRes(.hq)) : (kCMVideoCodecType_H264, .h264)
        // The writer may say yes to what no encoder can do.
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: 1920, height: 1080, codecType: type, encoderSpecification: nil,
            imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil,
            compressionSessionOut: &session)
        guard status == noErr, let session else { return false }
        VTCompressionSessionInvalidate(session)
        // Nothing is written until a writer starts.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        let format = MovieWriter.Format(
            width: 1920, height: 1080, fps: 30, rotation: 0, content: FileFormat(codec, .rec709, megabits: 30))
        return (try? AVAssetWriter(outputURL: file, fileType: .mov))?
            .canApply(outputSettings: format.videoSettings, forMediaType: .video) == true
    }
}
