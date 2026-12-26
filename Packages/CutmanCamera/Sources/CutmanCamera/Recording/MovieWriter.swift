import AVFoundation
import CoreGraphics
import Foundation
import VideoToolbox

public struct RecordedFile: Sendable, Equatable {
    public var url: URL
    public var seconds: Double
    public var bytes: Int64
    public var frames: Int
    /// Frames the writer could not take in time.
    public var dropped: Int
}

public enum MovieWriterError: Error, Sendable, Equatable {
    case cannotStart(String, [ErrorCause] = [])
    case failed(String, [ErrorCause] = [])
    /// The volume is full, or the file as big as it can be there.
    case noSpace([ErrorCause] = [])
    /// Nothing was recorded: there is no file to keep.
    case empty

    init(_ error: (any Error)?, _ fallback: String) {
        let cause = (error as NSError?)?.userInfo[NSUnderlyingErrorKey] as? NSError
        let isTooBig = cause?.domain == NSPOSIXErrorDomain && cause?.code == Int(EFBIG)
        if (error as? AVError)?.code == .diskFull || isTooBig {
            self = .noSpace(error.map(ErrorCause.chain) ?? [])
        } else {
            self = .failed(error?.localizedDescription ?? fallback, error.map(ErrorCause.chain) ?? [])
        }
    }

    /// What iOS said.
    var causes: [ErrorCause] {
        switch self {
        case .cannotStart(_, let causes), .failed(_, let causes), .noSpace(let causes): causes
        case .empty: []
        }
    }
}

/// One `.MOV`, of any `FileFormat`, written in fragments:
/// what is on disk opens even if the app dies.
///
/// Confined to the frames' queue, `finish` included (its await does not touch
/// the counters).
public final class MovieWriter: @unchecked Sendable {
    // @unchecked: see above, one queue owns it.
    public struct Format {
        public var content = FileFormat.standard
        /// Seconds between fragments: the most a crash can lose.
        public var fragmentSeconds = MovieWriter.fragmentSeconds
        public var width: Int
        public var height: Int
        public var fps: Int
        /// Clockwise degrees to show the frame upright: 0, 90, 180, 270.
        public var rotation: Int
        /// From `recommendedVideoSettings`; `nil` lets AVFoundation choose.
        public var video: [String: Any]?
        /// `nil` = «Video senza audio».
        public var audio: [String: Any]?

        public init(
            width: Int, height: Int, fps: Int, rotation: Int, video: [String: Any]? = nil, audio: [String: Any]? = nil,
            content: FileFormat = .standard, fragmentSeconds: Double = MovieWriter.fragmentSeconds
        ) {
            self.content = content
            self.fragmentSeconds = fragmentSeconds
            self.width = width
            self.height = height
            self.fps = fps
            self.rotation = rotation
            self.video = video
            self.audio = audio
        }

        /// What is kept of these frames for a shape; `nil` = all.
        func crop(_ shape: VideoShape) -> FrameCrop? { shape.crop(width: width, height: height, rotation: rotation) }

        /// Of the frames once they are cut. The advice was for the whole ones:
        /// so many bits a second for each pixel, as before.
        func cut(to part: FrameCrop?) -> Format {
            guard let part else { return self }
            var format = self
            (format.width, format.height) = (part.width, part.height)
            var compression = video?[AVVideoCompressionPropertiesKey] as? [String: Any]
            if let rate = compression?[AVVideoAverageBitRateKey] as? NSNumber {
                let share = Double(part.width * part.height) / Double(width * height)
                compression?[AVVideoAverageBitRateKey] = Int(rate.doubleValue * share)
                format.video?[AVVideoCompressionPropertiesKey] = compression
            }
            return format
        }

        /// For `AVAssetWriterInput`. The advice of a session in 10 bit is for
        /// 10 bit, also when the file is the Standard one.
        var videoSettings: [String: Any] {
            var settings = video ?? [:]
            settings[AVVideoWidthKey] = width
            settings[AVVideoHeightKey] = height
            settings[AVVideoColorPropertiesKey] = content.colour.properties
            var compression = settings[AVVideoCompressionPropertiesKey] as? [String: Any] ?? [:]
            switch content.codec {
            case .hevc:
                settings[AVVideoCodecKey] = settings[AVVideoCodecKey] ?? AVVideoCodecType.hevc
                let profile = AVVideoProfileLevelKey
                if content.isOriginal {
                    settings[AVVideoCodecKey] = AVVideoCodecType.hevc
                    compression[profile] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
                } else {
                    compression[profile] = kVTProfileLevel_HEVC_Main_AutoLevel as String
                }
            case .h264:
                settings[AVVideoCodecKey] = AVVideoCodecType.h264
                compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            case .proRes(let kind):
                settings[AVVideoCodecKey] = kind.av
                // Its kind is its quality: nothing to ask of the encoder.
                compression = [:]
            }
            if !content.isOriginal { Self.ofHDR.forEach { compression[$0 as String] = nil } }
            if let megabits = content.megabits {
                compression[AVVideoAverageBitRateKey] = megabits * 1_000_000
                // It would win over the rate.
                compression[AVVideoQualityKey] = nil
            }
            settings[AVVideoCompressionPropertiesKey] = compression.isEmpty ? nil : compression
            return settings
        }

        /// In the advice of a session in HDR; wrong in a file in Rec.709.
        private static var ofHDR: [CFString] {
            [
                kVTCompressionPropertyKey_HDRMetadataInsertionMode, kVTCompressionPropertyKey_PreserveDynamicHDRMetadata,
                kVTCompressionPropertyKey_MasteringDisplayColorVolume, kVTCompressionPropertyKey_ContentLightLevelInfo,
                kVTCompressionPropertyKey_ColorPrimaries, kVTCompressionPropertyKey_TransferFunction,
                kVTCompressionPropertyKey_YCbCrMatrix,
            ]
        }
    }

    /// On the phone's own storage.
    public static let fragmentSeconds = 2.0
    /// On an external drive: Apple asks for 10 or more, for speed
    /// (`movieFragmentInterval`).
    public static let driveFragmentSeconds = 10.0

    public let url: URL
    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let frameDuration: CMTime
    private(set) var firstTime: CMTime?
    private var lastTime = CMTime.zero
    private var frames = 0
    private(set) var dropped = 0
    /// Frames the encoder was not ready for: on an iPhone it stops for a
    /// moment when the first fragment goes to disk.
    private var waiting: [(frame: CVPixelBuffer, time: CMTime)] = []
    static let maxWaiting = 8
    /// Tests stop the encoder with this: on a Mac it never pauses by itself.
    var paused = false

    public init(url: URL, format: Format) throws {
        self.url = url
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: format.fragmentSeconds, preferredTimescale: 600)
        let settings = format.videoSettings
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw MovieWriterError.cannotStart("video settings")
        }
        videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.expectsMediaDataInRealTime = true
        videoInput.transform = Self.transform(rotation: format.rotation, width: format.width, height: format.height)
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput)
        writer.add(videoInput)
        if let audio = format.audio, writer.canApply(outputSettings: audio, forMediaType: .audio) {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audio)
            input.expectsMediaDataInRealTime = true
            writer.add(input)
            audioInput = input
        } else {
            audioInput = nil
        }
        frameDuration = CMTime(value: 1, timescale: CMTimeScale(format.fps))
        guard writer.startWriting() else {
            throw MovieWriterError.cannotStart(
                writer.error?.localizedDescription ?? "unknown", writer.error.map(ErrorCause.chain) ?? [])
        }
    }

    static func transform(rotation: Int, width: Int, height: Int) -> CGAffineTransform {
        let w = CGFloat(width)
        let h = CGFloat(height)
        // Exact numbers: cos(90°) computed is not zero, and players then see a skew.
        switch ((rotation % 360) + 360) % 360 {
        case 90: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
        case 180: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
        case 270: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
        default: return .identity
        }
    }

    /// Frames not given to the encoder yet: they hold memory.
    var held: Int { waiting.count }

    /// Whether the next frame would be taken. The camera cannot wait for it;
    /// tests, which run faster than the encoder, do.
    var isReady: Bool { !paused && videoInput.isReadyForMoreMediaData }
    var isReadyForAudio: Bool { audioInput?.isReadyForMoreMediaData ?? true }

    /// The first frame starts the movie.
    public func append(_ frame: CVPixelBuffer, at time: CMTime) throws {
        try check()
        if firstTime == nil {
            writer.startSession(atSourceTime: time)
            firstTime = time
        }
        waiting.append((frame, time))
        try writeWaiting()
        if waiting.count > Self.maxWaiting {
            waiting.removeFirst()
            dropped += 1
        }
    }

    /// Gives the encoder what it was not ready for.
    func retry() throws {
        try check()
        try writeWaiting()
    }

    private func writeWaiting() throws {
        while let next = waiting.first, isReady {
            guard adaptor.append(next.frame, withPresentationTime: next.time) else {
                try check()
                throw MovieWriterError.failed("append")
            }
            waiting.removeFirst()
            frames += 1
            lastTime = next.time
        }
    }

    /// Sound from before the first frame is left out.
    public func append(audio sample: CMSampleBuffer) throws {
        try check()
        guard let audioInput, let firstTime, audioInput.isReadyForMoreMediaData,
            CMSampleBufferGetPresentationTimeStamp(sample) >= firstTime
        else { return }
        if !audioInput.append(sample) { try check() }
    }

    /// What is on disk now.
    public var bytes: Int64 {
        // A fresh URL: resource values are cached per URL instance.
        let size = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey]).fileSize
        return Int64(size ?? 0)
    }

    public func finish() async throws -> RecordedFile {
        // The last frames may still be waiting: two seconds at most.
        for _ in 0..<400 where !waiting.isEmpty {
            try check()
            try writeWaiting()
            if !waiting.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        }
        dropped += waiting.count
        waiting = []
        guard let firstTime, frames > 0 else {
            writer.cancelWriting()
            throw MovieWriterError.empty
        }
        try check()
        videoInput.markAsFinished()
        audioInput?.markAsFinished()
        let end = lastTime + frameDuration
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw MovieWriterError(writer.error, "finish")
        }
        return RecordedFile(
            url: url, seconds: (end - firstTime).seconds, bytes: bytes, frames: frames, dropped: dropped)
    }

    private func check() throws {
        if writer.status == .failed {
            throw MovieWriterError(writer.error, "unknown")
        }
    }
}

extension VideoColour {
    /// What is written in the file. None for the Log: it would be converted;
    /// the colours of its frames are written as they are, «Apple Log» included.
    fileprivate var properties: [String: String]? {
        switch self {
        case .rec709:
            [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        case .hdr:
            [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        case .log: nil
        }
    }
}

extension ProResKind {
    var av: AVVideoCodecType {
        switch self {
        case .proxy: .proRes422Proxy
        case .lt: .proRes422LT
        case .plain: .proRes422
        case .hq: .proRes422HQ
        }
    }

    var type: CMVideoCodecType {
        switch self {
        case .proxy: kCMVideoCodecType_AppleProRes422Proxy
        case .lt: kCMVideoCodecType_AppleProRes422LT
        case .plain: kCMVideoCodecType_AppleProRes422
        case .hq: kCMVideoCodecType_AppleProRes422HQ
        }
    }
}
