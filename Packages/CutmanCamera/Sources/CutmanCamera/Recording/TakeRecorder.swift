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
        /// Those on the drive; `nil` = it does not answer.
        public var drive: [SegmentedRecorder.Outcome]? = []
        /// The second file had stopped by itself.
        public var stopped: SecondFile.Stop?

        public init(
            phone: [SegmentedRecorder.Outcome] = [], drive: [SegmentedRecorder.Outcome]? = [],
            stopped: SecondFile.Stop? = nil
        ) {
            self.phone = phone
            self.drive = drive
            self.stopped = stopped
        }
    }

    private let take: Take
    private let main: SegmentedRecorder?
    private let second: SecondFile?

    /// - Parameters:
    ///   - limit: of a file for the regia.
    ///   - format: size, rate, rotation and the advice of iOS for a content.
    public init(
        _ take: Take, limit: Int64 = SegmentedRecorder.maxFileBytes, format: (SaveFormat) -> MovieWriter.Format
    ) throws {
        self.take = take
        main = try take.plan.main.map { plan in
            let format = format(.standard)
            return try SegmentedRecorder(limit: limit) { _ in
                try MovieWriter(url: try take.newMain(plan), format: format)
            }
        }
        second = take.plan.second.map { plan in
            var format = format(plan.format)
            format.content = plan.format
            format.fragmentSeconds = plan.isOnDrive ? MovieWriter.driveFragmentSeconds : MovieWriter.fragmentSeconds
            return SecondFile(
                .init(
                    format: format, isOnDrive: plan.isOnDrive,
                    newFile: { _ in try take.newSecond(plan) }, located: { take.located($0) },
                    trouble: { take.trouble(plan) }, stopped: take.secondStopped))
        }
    }

    /// When there is only the second file, the take starts once it is open.
    /// - Returns: false = there is no file to record on.
    public func opened() async -> Bool {
        guard main == nil, let second else { return true }
        return await second.opened()
    }

    /// - Parameters:
    ///   - standard: Rec.709, with the LUT if it goes in the video; `nil` = a
    ///     Log frame that could not be converted: its file goes on without it.
    ///   - original: as the camera gave it.
    public func append(standard: CVPixelBuffer?, original: CVPixelBuffer, at time: CMTime) throws {
        // First: the file for the regia.
        if let standard { try main?.append(standard, at: time) }
        if let frame = take.plan.second?.format.isLog == true ? original : standard { second?.append(frame, at: time) }
        if main == nil, let stop = second?.stopped { throw Failure.onlyFileStopped(stop.cause) }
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

    /// Closes everything. The files of the drive are written down here.
    public func finish() async -> Outcome {
        async let kept = second?.finish()
        var outcome = Outcome()
        outcome.phone = await main?.finish() ?? []
        guard second != nil else { return outcome }
        let others = await kept
        outcome.stopped = second?.stopped
        if take.plan.second?.isOnDrive == true {
            outcome.drive = others
            await take.settle(others ?? [])
        } else {
            outcome.phone += others ?? []
        }
        return outcome
    }
}
