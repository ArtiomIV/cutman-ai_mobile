import AVFoundation
import CoreGraphics
import Foundation

public struct RecordedFile: Sendable, Equatable {
    public var url: URL
    public var seconds: Double
    public var bytes: Int64
    public var frames: Int
    /// Frames the writer could not take in time.
    public var dropped: Int
}

public enum MovieWriterError: Error, Sendable, Equatable {
    case cannotStart(String)
    case failed(String)
    /// Nothing was recorded: there is no file to keep.
    case empty
}

/// One `.MOV`, HEVC Rec.709, written in fragments: what is on disk opens even
/// if the app dies.
///
/// Confined to the frames' queue, `finish` included (its await does not touch
/// the counters).
public final class MovieWriter: @unchecked Sendable {
    // @unchecked: see above, one queue owns it.
    public struct Format {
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
            width: Int, height: Int, fps: Int, rotation: Int, video: [String: Any]? = nil, audio: [String: Any]? = nil
        ) {
            self.width = width
            self.height = height
            self.fps = fps
            self.rotation = rotation
            self.video = video
            self.audio = audio
        }
    }

    /// Seconds between fragments: the most a crash can lose.
    public static let fragmentSeconds = 2.0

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
        writer.movieFragmentInterval = CMTime(seconds: Self.fragmentSeconds, preferredTimescale: 600)
        var settings = format.video ?? [AVVideoCodecKey: AVVideoCodecType.hevc]
        settings[AVVideoWidthKey] = format.width
        settings[AVVideoHeightKey] = format.height
        settings[AVVideoColorPropertiesKey] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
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
            throw MovieWriterError.cannotStart(writer.error?.localizedDescription ?? "unknown")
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

    /// Whether the next frame would be taken. The camera cannot wait for it;
    /// tests, which run faster than the encoder, do.
    var isReady: Bool { !paused && videoInput.isReadyForMoreMediaData }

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
            throw MovieWriterError.failed(writer.error?.localizedDescription ?? "finish")
        }
        return RecordedFile(
            url: url, seconds: (end - firstTime).seconds, bytes: bytes, frames: frames, dropped: dropped)
    }

    private func check() throws {
        if writer.status == .failed {
            throw MovieWriterError.failed(writer.error?.localizedDescription ?? "unknown")
        }
    }
}
