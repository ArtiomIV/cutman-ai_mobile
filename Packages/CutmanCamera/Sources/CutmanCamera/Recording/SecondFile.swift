import AVFoundation
import Foundation

/// The other file of a take: the one the operator keeps, on a drive or on the
/// phone. It has its own queue, and holds few frames: what goes wrong here
/// never slows nor stops the file for the regia.
///
/// When it cannot go on (drive pulled out, full, too slow) it closes what it
/// has and says so once. What reached the drive can be played: the movie is
/// written in fragments, and each is pushed down to the drive.
public final class SecondFile: @unchecked Sendable {
    // @unchecked: `state` is touched only under `lock`; `recorder`, `stage`,
    // `isFailureTold` and `isRetrying` only on `queue`, `sinceFlush` only on
    // `disk`.
    public enum StopCause: Sendable, Equatable {
        case disconnected, full, tooSlow
        /// The file is on the phone, which cannot write two.
        case phoneTooSlow
        case failed
    }

    public struct Stop: Sendable, Equatable {
        public var cause: StopCause
        /// Recorded and playable for sure.
        public var seconds: Double
    }

    struct Setup {
        var format: MovieWriter.Format
        var isOnDrive: Bool
        /// The only file of a take on the phone goes on with holes, as the
        /// Standard does: there is nothing to protect from it.
        var endsWhenSlow = true
        /// Where the next file goes. Called on the queue of this file.
        var newFile: (_ index: Int) throws -> ScopedFile
        /// The file exists now.
        var located: @Sendable (ScopedFile) -> Void = { _ in }
        /// Why the drive cannot go on; asked every second.
        var trouble: @Sendable () -> StopCause? = { nil }
        /// The file system of a file on a drive.
        var volume: @Sendable (URL) -> DriveVolume? = { _ in nil }
        /// What iOS answered, to be written down; no error = the volume is odd.
        var failed: @Sendable (DriveFailure.Stage, (any Error)?, URL?) -> Void = { _, _, _ in }
        /// Told again if the close shows that more was saved.
        var stopped: @Sendable (Stop) -> Void = { _ in }
    }

    /// The camera has few buffers, and these may be its own: when they are all
    /// held it stops, and with it the file for the regia.
    static let maxHeld = MovieWriter.maxWaiting
    static let maxHeldBeforeOpening = 3
    /// The longest wait for a file to open, or for one on the phone to close.
    static let patience = 5.0

    private typealias Pending = (frame: Unchecked<CVPixelBuffer>, time: CMTime)

    private struct State {
        /// Not given to the encoder yet.
        var pending: [Pending] = []
        var losses = Losses()
        var dropped = 0
        var skipped = 0
        var isOpen = false
        var isStopped = false
        var isClosing = false
        var stop: Stop?
        var first: CMTime?
        /// Given to the encoder, and safe on disk.
        var seconds = 0.0
        var safeSeconds = 0.0
        var files: [ScopedFile] = []
        var unlocated: [ScopedFile] = []

        var room: Int { (isOpen ? SecondFile.maxHeld : SecondFile.maxHeldBeforeOpening) - pending.count }
    }

    private let setup: Unchecked<Setup>
    private let fps: Int
    private let queue = DispatchQueue(label: "cutman.camera.second", qos: .userInitiated)
    private let disk = DispatchQueue(label: "cutman.camera.second.disk", qos: .utility)
    private let lock = NSLock()
    private var state = State()
    private let opening = Later<Bool>()
    /// The files are closed for real: however late, their results.
    let ended = Later<[SegmentedRecorder.Outcome]>()
    private var recorder: SegmentedRecorder?
    /// What the next error is of.
    private var stage = DriveFailure.Stage.newFile
    private var isFailureTold = false
    private var isRetrying = false
    private let timer: any DispatchSourceTimer
    private var sinceFlush = 0.0

    /// Opens the first file, without waiting for it.
    init(_ setup: Setup) {
        self.setup = Unchecked(setup)
        fps = setup.format.fps
        timer = DispatchSource.makeTimerSource(queue: disk)
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { [weak self] in self?.everySecond() }
        timer.resume()
        queue.async { self.open() }
    }

    deinit { timer.cancel() }

    // MARK: - Writing

    /// Never waits.
    func append(_ frame: CVPixelBuffer, at time: CMTime) {
        let isTooSlow: Bool? = lock.withLock {
            guard !state.isStopped else { return nil }
            guard state.room <= 0 else {
                state.pending.append((Unchecked(frame), time))
                return false
            }
            if state.isOpen {
                state.dropped += 1
            } else {
                // The newest: a file that opens late begins late, whole.
                state.pending.removeFirst()
                state.pending.append((Unchecked(frame), time))
                state.skipped += 1
            }
            // Opening takes longer than a frame, on a slow drive much longer.
            return state.losses.add(at: time.seconds, limit: state.isOpen ? fps : fps * 3)
        }
        guard let isTooSlow else { return }
        if isTooSlow, setup.value.endsWhenSlow { return stop(setup.value.isOnDrive ? .tooSlow : .phoneTooSlow) }
        queue.async { self.drain() }
    }

    /// On `queue`. What the encoder does not take is offered again soon, and
    /// not with the next frame: when they are all held there is no next one.
    private func drain() {
        guard let recorder else { return }
        do {
            try recorder.retry()
            while recorder.isReady, let next = nextPending() {
                try give(next, to: recorder)
            }
        } catch {
            return fail(error)
        }
        guard !isRetrying, recorder.held > 0 || lock.withLock({ !state.pending.isEmpty }) else { return }
        isRetrying = true
        queue.asyncAfter(deadline: .now() + 0.01) {
            self.isRetrying = false
            self.drain()
        }
    }

    private func nextPending() -> Pending? {
        lock.withLock { state.pending.isEmpty ? nil : state.pending.removeFirst() }
    }

    /// On `queue`. A frame that is not taken is lost.
    private func give(_ next: Pending, to recorder: SegmentedRecorder) throws {
        do {
            try recorder.append(next.frame.value, at: next.time)
        } catch {
            lose(1)
            throw error
        }
        lock.withLock {
            let first = state.first ?? next.time
            state.first = first
            state.seconds = (next.time - first).seconds
        }
    }

    private func lose(_ frames: Int) { lock.withLock { state.dropped += frames } }

    func append(audio sample: CMSampleBuffer) {
        guard lock.withLock({ !state.isStopped }) else { return }
        let box = Unchecked(sample)
        queue.async {
            guard let recorder = self.recorder, !self.lock.withLock({ self.state.isStopped }) else { return }
            do {
                try recorder.append(audio: box.value)
            } catch {
                self.fail(error)
            }
        }
    }

    /// On `queue`.
    private func open() {
        let setup = setup.value
        do {
            recorder = try SegmentedRecorder(limit: .max) { index in
                self.stage = .newFile
                let file = try setup.newFile(index)
                self.stage = .start
                self.lock.withLock {
                    self.state.files.append(file)
                    self.state.unlocated.append(file)
                }
                let writer = try MovieWriter(url: file.url, format: setup.format)
                self.stage = .append
                return writer
            }
            if let file = lock.withLock({ state.files.first }), let volume = setup.volume(file.url) {
                recorder?.limit = volume.fileLimit
                if volume.hasOddMaximum { setup.failed(.sizeLimit, nil, file.url) }
            }
            lock.withLock {
                state.isOpen = true
                // Those of the opening say nothing of how it writes.
                state.losses = Losses()
            }
            opening.set(true)
            disk.async { self.locate() }
            drain()
        } catch {
            fail(error)
        }
    }

    // MARK: - Trouble

    /// On `queue`.
    private func fail(_ error: any Error) {
        guard beginStop() else { return }
        tell(cause(of: error), seconds: lock.withLock { state.safeSeconds })
        note(stage, error)
    }

    /// On `queue`, after `tell`: it asks the drive, which may take its time.
    /// The first one only: closing a file that failed says the same again.
    private func note(_ stage: DriveFailure.Stage, _ error: any Error) {
        guard !isFailureTold else { return }
        isFailureTold = true
        setup.value.failed(stage, error, lock.withLock { state.files.last?.url })
    }

    /// On `queue`. The error of a drive that was pulled out says nothing, and
    /// may come before iOS notices: it gets a second.
    private func cause(of error: any Error) -> StopCause {
        if case MovieWriterError.noSpace = error { return .full }
        if error as? DriveError == .missing { return .disconnected }
        var cause = setup.value.trouble()
        for _ in 0..<10 where cause == nil && setup.value.isOnDrive {
            usleep(100_000)
            cause = setup.value.trouble()
        }
        return cause ?? .failed
    }

    /// Closes the file for good; the first cause is the one told.
    func stop(_ cause: StopCause) {
        guard beginStop() else { return }
        // Closed as it should be it has everything. A drive that is gone, or
        // that does not keep up, may not close it: only what is safe.
        let isSure = cause != .disconnected && cause != .tooSlow
        tell(cause, seconds: lock.withLock { isSure ? state.seconds : state.safeSeconds })
    }

    /// From here on no frame is taken, and none is held.
    private func beginStop() -> Bool {
        let isFirst = lock.withLock {
            defer {
                state.isStopped = true
                state.dropped += state.pending.count
                state.pending = []
            }
            return !state.isStopped
        }
        opening.set(false)
        return isFirst
    }

    private func tell(_ cause: StopCause, seconds: Double) {
        let stop = Stop(cause: cause, seconds: seconds)
        lock.withLock { state.stop = stop }
        setup.value.stopped(stop)
        close()
    }

    /// Why it stopped by itself; `nil` = it did not.
    var stopped: Stop? { lock.withLock { state.stop } }

    /// Whether the next frame would be taken. The camera cannot wait for it;
    /// tests, which run faster than the encoder, do.
    var isReady: Bool { lock.withLock { state.isStopped || state.room > 0 } }

    var isOpen: Bool { lock.withLock { state.isOpen } }

    /// Frames missing inside the file.
    var dropped: Int { lock.withLock { state.dropped } }

    /// Frames from before the file was open: it begins after them.
    var skipped: Int { lock.withLock { state.skipped } }

    /// Given to the encoder.
    var seconds: Double { lock.withLock { state.seconds } }

    /// On `disk`.
    private func everySecond() {
        guard lock.withLock({ !state.isStopped }) else { return }
        if let cause = setup.value.trouble() { return stop(cause) }
        let (current, seconds) = lock.withLock { (state.files.last, state.seconds) }
        locate()
        sinceFlush += 1
        guard sinceFlush >= setup.value.format.fragmentSeconds, let current else { return }
        sinceFlush = 0
        if setup.value.isOnDrive {
            let descriptor = Darwin.open(current.url.path, O_RDONLY)
            guard descriptor >= 0 else { return }
            DiskFlush.flush(descriptor)
            Darwin.close(descriptor)
        }
        // The last fragment may not have been complete yet, and the encoder is
        // a little behind.
        lock.withLock { state.safeSeconds = max(0, seconds - setup.value.format.fragmentSeconds - 1) }
    }

    /// Files that exist by now can be found again after the app is closed.
    private func locate() {
        let files = lock.withLock {
            defer { state.unlocated = [] }
            return state.unlocated
        }
        for file in files {
            if FileManager.default.fileExists(atPath: file.url.path) {
                setup.value.located(file)
            } else {
                lock.withLock { state.unlocated.append(file) }
            }
        }
    }

    // MARK: - The end

    /// Returns when the first file is open.
    /// - Returns: false = it could not be, not in time, or cancelled.
    func opened(within seconds: Double = patience) async -> Bool { await opening.get(within: seconds) == true }

    /// Closes the files, if it did not stop before.
    /// - Returns: `nil` = not in time. `ended` says when it is.
    func finish(within seconds: Double) async -> [SegmentedRecorder.Outcome]? {
        close()
        if let outcomes = await ended.get(within: seconds) { return outcomes }
        // The frames still held may be the camera's own.
        _ = beginStop()
        return nil
    }

    /// After every frame already taken. Once.
    private func close() {
        let isFirst = lock.withLock {
            defer { state.isClosing = true }
            return !state.isClosing
        }
        guard isFirst else { return }
        timer.cancel()
        queue.async { self.closeNow() }
    }

    /// On `queue`.
    private func closeNow() {
        let left = lock.withLock {
            defer {
                state.isStopped = true
                state.pending = []
            }
            return state.pending
        }
        guard let recorder else {
            // It could not be opened: nothing is in what it began.
            lose(left.count)
            return end(
                lock.withLock { state.files }.map { .init(url: $0.url, result: .failure(MovieWriterError.empty)) })
        }
        self.recorder = nil
        // One that fails says why again when it is closed.
        for next in left { try? give(next, to: recorder) }
        Task {
            let outcomes = await recorder.finish()
            queue.async { self.end(outcomes) }
        }
    }

    /// On `queue`.
    private func end(_ outcomes: [SegmentedRecorder.Outcome]) {
        let saved = outcomes.compactMap { try? $0.result.get() }
        lose(saved.reduce(0) { $0 + $1.dropped })
        let error = outcomes.lazy.compactMap { outcome -> (any Error)? in
            guard case .failure(let error) = outcome.result, error as? MovieWriterError != .empty else { return nil }
            return error
        }.first
        if let error, stopped == nil {
            tell(cause(of: error), seconds: lock.withLock { state.safeSeconds })
        } else if error == nil, !saved.isEmpty, stopped?.cause == .tooSlow {
            tell(.tooSlow, seconds: saved.reduce(0) { $0 + $1.seconds })
        }
        if let error { note(.finish, error) }
        // The last chance, while the access is open.
        if setup.value.isOnDrive { locate() }
        lock.withLock { state.files }.forEach { $0.close() }
        ended.set(outcomes)
    }
}

/// When losing frames means that the file cannot keep up: as many as `limit`
/// in ten seconds. A few, now and then, are the encoder's.
struct Losses {
    static let window = 10.0
    private var times: [Double] = []

    /// - Returns: whether it is too much.
    mutating func add(at time: Double, limit: Int) -> Bool {
        times.removeAll { $0 < time - Self.window }
        times.append(time)
        return times.count >= limit
    }
}
