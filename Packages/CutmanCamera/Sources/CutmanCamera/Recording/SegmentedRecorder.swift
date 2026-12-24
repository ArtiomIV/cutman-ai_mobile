import AVFoundation
import Foundation

/// A recording that never grows a file past the regia's limit (20 GB): near
/// it, the next frame opens a new file. No frame is lost or written twice.
///
/// Confined to the frames' queue.
public final class SegmentedRecorder: @unchecked Sendable {
    // @unchecked: see above, one queue owns it.
    public static let maxFileBytes: Int64 = 19 * 1000 * 1000 * 1000

    public struct Outcome: Sendable {
        public let url: URL
        public let result: Result<RecordedFile, any Error>
    }

    var limit: Int64
    private let checkEvery: Int
    private let makeWriter: (_ index: Int) throws -> MovieWriter
    private var current: MovieWriter
    /// The file before, open until its last sound has arrived.
    private var previous: (writer: MovieWriter, framesSince: Int)?
    private var closing: [Task<Outcome, Never>] = []
    private var droppedBefore = 0
    private var index = 0
    private var count = 0

    /// - Parameter makeWriter: a writer on a new file; called for file 0 at once.
    public init(
        limit: Int64 = SegmentedRecorder.maxFileBytes, checkEvery: Int = 30,
        makeWriter: @escaping (_ index: Int) throws -> MovieWriter
    ) throws {
        self.limit = limit
        self.checkEvery = max(1, checkEvery)
        self.makeWriter = makeWriter
        current = try makeWriter(0)
    }

    public func append(_ frame: CVPixelBuffer, at time: CMTime) throws {
        if count > 0, count % checkEvery == 0, current.bytes >= limit {
            closePrevious()
            let next = try makeWriter(index + 1)
            index += 1
            previous = (current, 0)
            current = next
        }
        count += 1
        try current.append(frame, at: time)
        if let open = previous {
            previous = (open.writer, open.framesSince + 1)
            // No sound at all: do not wait for it for ever.
            if open.framesSince >= checkEvery { closePrevious() }
        }
    }

    public func append(audio sample: CMSampleBuffer) throws {
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        if let open = previous, let start = current.firstTime {
            if time < start {
                try open.writer.append(audio: sample)
                return
            }
            closePrevious()
        }
        try current.append(audio: sample)
    }

    var isReady: Bool { current.isReady }
    var isReadyForAudio: Bool { current.isReadyForAudio && previous?.writer.isReadyForAudio != false }

    /// Frames the files could not take, until now.
    var dropped: Int { droppedBefore + (previous?.writer.dropped ?? 0) + current.dropped }

    /// Frames kept in memory, the file before included.
    var held: Int { current.held + (previous?.writer.held ?? 0) }

    func retry() throws {
        try previous?.writer.retry()
        try current.retry()
    }

    /// Bytes of the file being written.
    public var currentBytes: Int64 { current.bytes }

    /// Closes everything. One result per file, in order: a file that failed
    /// does not hide the others.
    public func finish() async -> [Outcome] {
        closePrevious()
        close(current)
        var files: [Outcome] = []
        for task in closing { files.append(await task.value) }
        closing = []
        return files
    }

    private func closePrevious() {
        guard let writer = previous?.writer else { return }
        previous = nil
        droppedBefore += writer.dropped
        close(writer)
    }

    private func close(_ writer: MovieWriter) {
        closing.append(
            Task {
                do {
                    return Outcome(url: writer.url, result: .success(try await writer.finish()))
                } catch {
                    return Outcome(url: writer.url, result: .failure(error))
                }
            })
    }
}
