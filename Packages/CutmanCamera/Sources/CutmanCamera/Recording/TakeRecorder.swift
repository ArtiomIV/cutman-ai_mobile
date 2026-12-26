import AVFoundation
import Foundation

/// The files of a take, while it is recorded: the Standard on the phone, the
/// second one, or both. Confined to the frames' queue, except `opened`.
public final class TakeRecorder: @unchecked Sendable {
    // @unchecked: see above, one queue owns it.
    public enum Failure: Error, Sendable, Equatable {
        /// The only file of the take ended: the take must end.
        case onlyFileStopped(SecondFile.StopCause)
    }

    public struct Outcome: Sendable {
        /// The files on the phone, one result each.
        public var phone: [SegmentedRecorder.Outcome] = []
        public var drive: [SegmentedRecorder.Outcome] = []
        /// The second file had stopped by itself.
        public var stopped: SecondFile.Stop?
        /// Frames missing inside the second file.
        public var dropped = 0
        /// The second file is still being closed: none of its results is above.
        public var late: Late?

        public init(phone: [SegmentedRecorder.Outcome] = []) { self.phone = phone }
    }

    /// A second file that takes longer to close than a take may wait.
    public struct Late: Sendable {
        /// Recorded in it.
        public var seconds: Double
        /// When it is closed, however long that takes.
        let end: Task<Outcome, Never>
    }

    /// How long a drive may hold the end of a take.
    static let moment = 0.5

    private let take: Take
    private let main: SegmentedRecorder?
    private let second: SecondFile?
    private var missing: Missing
    /// «Proporzioni»; `nil` = the frames are written whole. Tests make it fail.
    var cut: ((CVPixelBuffer) throws -> CVPixelBuffer)?

    /// - Parameters:
    ///   - limit: of a file for the regia.
    ///   - format: size of the frames, rate, rotation and the advice of iOS for
    ///     a content. The shape of the take is cut out of them here.
    public init(
        _ take: Take, limit: Int64 = SegmentedRecorder.maxFileBytes, format: (FileFormat) -> MovieWriter.Format
    ) throws {
        self.take = take
        let whole = format(.standard)
        let part = whole.crop(take.shape)
        if let part {
            let cropper = try FrameCropper()
            cut = { try cropper.cut(part, of: $0) }
        }
        let standard = whole.cut(to: part)
        missing = Missing(limit: standard.fps)
        main = try take.plan.main.map { plan in
            try SegmentedRecorder(limit: limit) { _ in
                try MovieWriter(url: try take.newMain(plan), format: standard)
            }
        }
        second = take.plan.second.map { plan in
            var format = format(plan.format).cut(to: part)
            format.content = plan.format
            format.fragmentSeconds = plan.isOnDrive ? MovieWriter.driveFragmentSeconds : MovieWriter.fragmentSeconds
            let (size, fps) = ("\(format.width)x\(format.height)", format.fps)
            return SecondFile(
                .init(
                    format: format, isOnDrive: plan.isOnDrive, endsWhenSlow: plan.isOnDrive || take.plan.main != nil,
                    newFile: { _ in try take.newSecond(plan) }, located: { take.located($0) },
                    trouble: { take.trouble(plan) }, volume: { take.volume(plan, at: $0) },
                    failed: { take.failed(plan, $0, $1, at: $2, size: size, fps: fps) }, stopped: take.secondStopped))
        }
    }

    /// When there is only the second file, the take starts once it is open.
    /// - Returns: false = there is no file to record on.
    public func opened() async -> Bool { await opened(within: SecondFile.patience) }

    func opened(within seconds: Double) async -> Bool {
        guard main == nil, let second else { return true }
        return await second.opened(within: seconds)
    }

    /// - Parameters:
    ///   - standard: Rec.709, with the LUT if it goes in the video; `nil` = a
    ///     Log or HDR frame that could not be converted: its file goes on
    ///     without it.
    ///   - original: as the camera gave it.
    ///
    /// One that cannot be cut is left out of its file, as one that could not be
    /// converted.
    public func append(standard: CVPixelBuffer?, original: CVPixelBuffer, at time: CMTime) throws {
        let isOriginal = take.plan.second?.format.isOriginal == true
        let standard = main != nil || !isOriginal ? standard.flatMap(shaped) : nil
        // First: the file for the regia.
        if let standard { try main?.append(standard, at: time) }
        let other = isOriginal ? shaped(original) : standard
        if missing.isTooMuch((main == nil ? other : standard) == nil) { take.standardMissing(second != nil && other != nil) }
        if let other { second?.append(other, at: time) }
        if main == nil, let stop = second?.stopped { throw Failure.onlyFileStopped(stop.cause) }
    }

    private func shaped(_ frame: CVPixelBuffer) -> CVPixelBuffer? {
        guard let cut else { return frame }
        return try? cut(frame)
    }

    public func append(audio sample: CMSampleBuffer) throws {
        try main?.append(audio: sample)
        second?.append(audio: sample)
    }

    /// For the tests, which are faster than the encoders; see `MovieWriter`.
    var isReady: Bool { !isMainBusy && second?.isReady != false }
    var isMainBusy: Bool { main?.isReady == false }

    /// Frames the main file could not take, or the only one.
    public var dropped: Int { main?.dropped ?? second?.dropped ?? 0 }
    /// Frames from before the second file was open.
    var skipped: Int { second?.skipped ?? 0 }

    /// Closes everything. The files of the drive are written down here. The
    /// phone's never wait for a drive: see `Outcome.late`.
    public func finish() async -> Outcome {
        // Both at once: the time of one is not added to the other's.
        async let others = second?.finish(within: take.plan.second?.isOnDrive == true ? Self.moment : SecondFile.patience)
        var outcome = Outcome(phone: await main?.finish() ?? [])
        guard let second else { return outcome }
        if let files = await others {
            let closed = await results(files, of: second)
            outcome.phone += closed.phone
            outcome.drive = closed.drive
            outcome.dropped = closed.dropped
        } else {
            outcome.late = Late(
                seconds: second.seconds,
                end: Task { await self.results(await second.ended.get() ?? [], of: second) })
        }
        outcome.stopped = second.stopped
        return outcome
    }

    private func results(_ files: [SegmentedRecorder.Outcome], of second: SecondFile) async -> Outcome {
        var outcome = Outcome()
        if take.plan.second?.isOnDrive == true {
            outcome.drive = files
            await take.settle(files)
        } else {
            outcome.phone = files
        }
        outcome.stopped = second.stopped
        outcome.dropped = second.dropped
        return outcome
    }
}

/// Frames that cannot be converted, or cut, one after the other: said once,
/// when they are as many as `limit`. One now and then is not worth a word.
struct Missing {
    let limit: Int
    private var count = 0

    init(limit: Int) { self.limit = limit }

    mutating func isTooMuch(_ isMissing: Bool) -> Bool {
        count = isMissing ? count + 1 : 0
        return count == limit
    }
}
