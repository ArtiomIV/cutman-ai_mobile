import AVFoundation
import Foundation

/// The way of `TakePlan.Mode.standardAfter`: the Standard for the regia is made
/// from the Log file after the stop. One at a time, oldest first. Nothing is
/// for the queue until it is whole; what was cut is made again from the start.
/// The app does not use it: the measures on the phone (T16.28.A) decide whether
/// it is hooked or deleted.
public actor StandardMaker {
    /// From a frame in Apple Log to the Rec.709 one of the file.
    public typealias Conversion = (CVPixelBuffer) throws -> CVPixelBuffer

    public struct Progress: Sendable, Equatable {
        public var recording: UUID
        /// 0...1.
        public var fraction: Double
    }

    enum Failure: Error, Equatable {
        case noVideo
        case unreadable
        case incomplete
    }

    private let store: RecordingStore
    private let conversion: @Sendable (StandardWork) throws -> Conversion
    private var isRunning = false

    /// - Parameter conversion: made once per file, with its LUT.
    public init(store: RecordingStore, conversion: @escaping @Sendable (StandardWork) throws -> Conversion) {
        self.store = store
        self.conversion = conversion
    }

    /// Makes all that is missing: after a take, at launch, when a drive comes
    /// back. Cancel it to leave the phone to a new take; the rest waits for
    /// the next call.
    /// - Returns: the new recordings, for the queue. A file that is not there
    ///   (its drive is away) or that failed is tried again next time.
    public func makeAll(progress: @escaping @Sendable (Progress) -> Void = { _ in }) async -> [StoredRecording] {
        guard !isRunning else { return [] }
        isRunning = true
        defer { isRunning = false }
        var made: [StoredRecording] = []
        for item in store.owingStandard where !Task.isCancelled {
            guard let work = item.kind.standard else { continue }
            var files = 0
            if work.made.isEmpty {
                guard let source = source(of: item),
                    let count = try? await make(item.id, from: source.url, work, progress)
                else { continue }
                source.close()
                files = count
            }
            made += (try? store.adoptStandard(of: item.id, files: files)) ?? []
        }
        return made
    }

    private func source(of item: StoredRecording) -> ScopedFile? {
        guard item.kind.drive != nil else { return ScopedFile(own: store.movieURL(item.id)) }
        return item.kind.drive?.bookmark.flatMap(ScopedFile.resolve)
    }

    /// - Returns: how many files (more than one only past the regia's limit).
    private func make(
        _ id: UUID, from url: URL, _ work: StandardWork, _ progress: @Sendable (Progress) -> Void
    ) async throws -> Int {
        let asset = AVURLAsset(url: url)
        guard let video = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.noVideo }
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        let (size, turn, rate) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let duration = try await asset.load(.duration).seconds
        let sound: [String: Any]? = if let audio { try await Self.audioSettings(audio) } else { nil }
        let source = try Source(asset, video: video, audio: audio, channels: sound?[AVNumberOfChannelsKey])
        let format = MovieWriter.Format(
            width: Int(size.width), height: Int(size.height), fps: max(1, Int(rate.rounded())),
            rotation: Int((atan2(turn.b, turn.a) * 180 / .pi).rounded()),
            video: [
                AVVideoCodecKey: AVVideoCodecType.hevc,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(work.bytesPerMinute * 8 / 60)],
            ], audio: sound)
        let store = store
        let recorder = try SegmentedRecorder { index in
            let file = store.unfinishedStandard(id, index)
            // Of a time it was cut.
            try? FileManager.default.removeItem(at: file)
            return try MovieWriter(url: file, format: format)
        }
        var files: [SegmentedRecorder.Outcome] = []
        do {
            let convert = try conversion(work)
            let frames = try await source.copy(to: recorder, convert) { seconds in
                progress(Progress(recording: id, fraction: duration > 0 ? min(1, seconds / duration) : 0))
            }
            files = await recorder.finish()
            let written = try files.map { try $0.result.get() }
            guard written.map(\.frames).reduce(0, +) == frames else { throw Failure.incomplete }
            return files.count
        } catch {
            if files.isEmpty { files = await recorder.finish() }
            for file in files { try? FileManager.default.removeItem(at: file.url) }
            throw error
        }
    }

    private static func audioSettings(_ track: AVAssetTrack) async throws -> [String: Any]? {
        let descriptions = try await track.load(.formatDescriptions)
        guard let format = descriptions.first?.audioStreamBasicDescription else { return nil }
        // Two at most: that is what AAC takes without a layout.
        return [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: format.mSampleRate,
            AVNumberOfChannelsKey: min(2, Int(format.mChannelsPerFrame)),
        ]
    }
}

/// Reads a movie, frames and sound in the order of their time.
private struct Source {
    private let reader: AVAssetReader
    private let video: AVAssetReaderTrackOutput
    private let audio: AVAssetReaderTrackOutput?

    init(_ asset: AVAsset, video: AVAssetTrack, audio: AVAssetTrack?, channels: Any?) throws {
        reader = try AVAssetReader(asset: asset)
        self.video = AVAssetReaderTrackOutput(
            track: video,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ])
        self.audio = audio.map {
            AVAssetReaderTrackOutput(
                track: $0, outputSettings: [
                    AVFormatIDKey: kAudioFormatLinearPCM, AVNumberOfChannelsKey: channels ?? 1,
                ])
        }
        reader.add(self.video)
        if let audio = self.audio { reader.add(audio) }
        guard reader.startReading() else { throw reader.error ?? StandardMaker.Failure.unreadable }
    }

    /// On the actor of whoever calls: the reader is not to be shared.
    /// - Returns: the frames read.
    func copy(
        to recorder: SegmentedRecorder, _ convert: StandardMaker.Conversion,
        isolation: isolated (any Actor)? = #isolation, progress: (Double) -> Void
    ) async throws -> Int {
        defer { if reader.status == .reading { reader.cancelReading() } }
        var frames = 0
        var frame = video.copyNextSampleBuffer()
        var sound = audio?.copyNextSampleBuffer()
        while let time = [frame, sound].compactMap({ $0.map(CMSampleBufferGetPresentationTimeStamp) }).min() {
            try Task.checkCancellation()
            if let now = frame, CMSampleBufferGetPresentationTimeStamp(now) == time {
                // One without samples only marks a gap; one without its picture
                // is a loss, and must not pass for a shorter movie.
                if CMSampleBufferGetNumSamples(now) > 0 {
                    guard let picture = CMSampleBufferGetImageBuffer(now) else {
                        throw StandardMaker.Failure.unreadable
                    }
                    try await wait { recorder.isReady }
                    try recorder.append(try autoreleasepool { try convert(picture) }, at: time)
                    frames += 1
                    if frames % 30 == 0 { progress(time.seconds) }
                }
                frame = video.copyNextSampleBuffer()
            } else if let now = sound {
                try await wait { recorder.isReadyForAudio }
                try recorder.append(audio: now)
                sound = audio?.copyNextSampleBuffer()
            }
        }
        // The drive may have gone in the middle: that is not the end.
        guard reader.status == .completed, frames > 0 else { throw reader.error ?? StandardMaker.Failure.unreadable }
        return frames
    }

    /// The encoder takes what it can; a long time without a sign is a failure.
    private func wait(isolation: isolated (any Actor)? = #isolation, _ isReady: () -> Bool) async throws {
        for _ in 0..<15_000 {
            if isReady() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw StandardMaker.Failure.incomplete
    }
}
