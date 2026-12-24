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
    // @unchecked: `state` is touched only under `lock`, `recorder` and
    // `isRetrying` only on `queue`, `sinceFlush` only on `disk`.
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
        /// Where the next file goes. Called on the queue of this file.
        var newFile: (_ index: Int) throws -> ScopedFile
        /// The file exists now.
        var located: @Sendable (ScopedFile) -> Void = { _ in }
        /// Why the drive cannot go on; asked every second.
        var trouble: @Sendable () -> StopCause? = { nil }
        var stopped: @Sendable (Stop) -> Void = { _ in }
    }

    /// The camera has few buffers, and these may be its own: when they are all
    /// held it stops, and with it the file for the regia.
    static let maxHeld = MovieWriter.maxWaiting
    /// A drive that hangs must not hold the end of the take.
    static let patience = 5.0

    private struct State {
        /// Frames on their way to `queue`, and those the encoder has not taken.
        var queued = 0
        var held = 0
        var losses = Losses()
        var dropped = 0
        var isOpen = false
        var isStopped = false
        var isClosing = false
        var stop: Stop?
        var first: CMTime?
        /// Given to the encoder, and safe on the drive.
        var seconds = 0.0
        var safeSeconds = 0.0
        var files: [ScopedFile] = []
        var unlocated: [ScopedFile] = []
        var outcomes: [SegmentedRecorder.Outcome]?
        var waiting: [Reply<Bool>] = []
    }

    private let setup: Unchecked<Setup>
    private let fps: Int
    private let queue = DispatchQueue(label: "cutman.camera.second", qos: .userInitiated)
    private let disk = DispatchQueue(label: "cutman.camera.second.disk", qos: .utility)
    private let lock = NSLock()
    private var state = State()
    private var recorder: SegmentedRecorder?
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
            if state.first == nil { state.first = time }
            guard state.queued + state.held < Self.maxHeld else {
                state.dropped += 1
                // Opening takes longer than a frame, on a slow drive much longer.
                return state.losses.add(at: time.seconds, limit: state.isOpen ? fps : fps * 3)
            }
            state.queued += 1
            return false
        }
        guard let isTooSlow else { return }
        if isTooSlow { return stop(setup.value.isOnDrive ? .tooSlow : .phoneTooSlow) }
        guard lock.withLock({ !state.isStopped }) else { return }
        let box = Unchecked(frame)
        queue.async {
            self.write { try $0.append(box.value, at: time) }
            let held = self.recorder?.held ?? 0
            self.lock.withLock {
                // Together: a frame between the two would be one too many.
                self.state.queued -= 1
                self.state.held = held
                if !self.state.isStopped, let first = self.state.first { self.state.seconds = (time - first).seconds }
            }
            self.release()
        }
    }

    /// On `queue`. Frames the encoder has not taken are offered again soon,
    /// and not with the next one: when they are all held there is no next one.
    private func release() {
        let held = recorder?.held ?? 0
        lock.withLock { state.held = held }
        guard held > 0, !isRetrying else { return }
        isRetrying = true
        queue.asyncAfter(deadline: .now() + 0.01) {
            self.isRetrying = false
            self.write { try $0.retry() }
            self.release()
        }
    }

    func append(audio sample: CMSampleBuffer) {
        guard lock.withLock({ !state.isStopped }) else { return }
        let box = Unchecked(sample)
        queue.async { self.write { try $0.append(audio: box.value) } }
    }

    /// On `queue`.
    private func write(_ append: (SegmentedRecorder) throws -> Void) {
        guard let recorder, !lock.withLock({ state.isStopped }) else { return }
        do {
            try append(recorder)
        } catch {
            fail(error)
        }
    }

    /// On `queue`.
    private func open() {
        let setup = setup.value
        do {
            recorder = try SegmentedRecorder(limit: .max) { index in
                let file = try setup.newFile(index)
                self.lock.withLock {
                    self.state.files.append(file)
                    self.state.unlocated.append(file)
                }
                return try MovieWriter(url: file.url, format: setup.format)
            }
            // FAT32 stops at 4 GB, exFAT and APFS never: there the operator's
            // file is one, however long.
            let volume = lock.withLock { state.files.first }.flatMap {
                try? $0.url.resourceValues(forKeys: [.volumeMaximumFileSizeKey]).volumeMaximumFileSize
            }
            if let volume { recorder?.limit = Int64(volume - volume / 20) }
            answer { $0.isOpen = true }
        } catch {
            fail(error)
        }
    }

    // MARK: - Trouble

    /// On `queue`. The error of a drive that was pulled out says nothing, and
    /// may come before iOS notices: it gets a second.
    private func fail(_ error: any Error) {
        guard beginStop() else { return }
        var cause = setup.value.trouble()
        if error as? MovieWriterError == .noSpace { cause = .full }
        if error as? DriveError == .missing { cause = .disconnected }
        for _ in 0..<10 where cause == nil && setup.value.isOnDrive {
            usleep(100_000)
            cause = setup.value.trouble()
        }
        tell(cause ?? .failed, isWriterAlive: false)
    }

    /// Closes the file for good; the first cause is the one told.
    func stop(_ cause: StopCause) {
        if beginStop() { tell(cause, isWriterAlive: cause != .disconnected) }
    }

    /// From here on no frame is taken.
    private func beginStop() -> Bool {
        lock.withLock {
            defer { state.isStopped = true }
            return !state.isStopped
        }
    }

    private func tell(_ cause: StopCause, isWriterAlive: Bool) {
        let stop = lock.withLock {
            // Closed as it should be, it has everything; cut, what is safe.
            let stop = Stop(cause: cause, seconds: isWriterAlive ? state.seconds : state.safeSeconds)
            state.stop = stop
            return stop
        }
        setup.value.stopped(stop)
        close()
    }

    /// Why it stopped by itself; `nil` = it did not.
    var stopped: Stop? { lock.withLock { state.stop } }

    /// Whether the next frame would be taken. The camera cannot wait for it;
    /// tests, which run faster than the encoder, do.
    var isReady: Bool { lock.withLock { state.isStopped || state.queued + state.held < Self.maxHeld } }

    /// Frames that are not in the file.
    var dropped: Int { lock.withLock { state.dropped } }

    /// On `disk`.
    private func everySecond() {
        guard lock.withLock({ !state.isStopped }) else { return }
        if let cause = setup.value.trouble() { return stop(cause) }
        guard setup.value.isOnDrive else { return }
        let (current, unlocated, seconds) = lock.withLock {
            defer { state.unlocated = [] }
            return (state.files.last, state.unlocated, state.seconds)
        }
        for file in unlocated {
            if FileManager.default.fileExists(atPath: file.url.path) {
                setup.value.located(file)
            } else {
                lock.withLock { state.unlocated.append(file) }
            }
        }
        sinceFlush += 1
        guard sinceFlush >= setup.value.format.fragmentSeconds, let current else { return }
        sinceFlush = 0
        let descriptor = Darwin.open(current.url.path, O_RDONLY)
        guard descriptor >= 0 else { return }
        DiskFlush.flush(descriptor)
        Darwin.close(descriptor)
        // The last fragment may not have been complete yet, and the encoder is
        // a little behind.
        lock.withLock { state.safeSeconds = max(0, seconds - setup.value.format.fragmentSeconds - 1) }
    }

    // MARK: - The end

    /// Returns when the first file is open.
    /// - Returns: false = it could not be, or not in time.
    func opened() async -> Bool {
        _ = await answered { $0.isOpen || $0.isStopped }
        return lock.withLock { state.isOpen && !state.isStopped }
    }

    /// Closes the files, if it did not stop before.
    /// - Returns: `nil` = the drive does not answer. What is on it is left as
    ///   after a crash.
    func finish() async -> [SegmentedRecorder.Outcome]? {
        close()
        _ = await answered { $0.outcomes != nil }
        return lock.withLock { state.outcomes }
    }

    /// After every frame already on its way. Once.
    private func close() {
        let isFirst = lock.withLock {
            defer { state.isClosing = true }
            return !state.isClosing
        }
        guard isFirst else { return }
        timer.cancel()
        queue.async {
            self.lock.withLock { self.state.isStopped = true }
            let recorder = self.recorder
            self.recorder = nil
            Task {
                let outcomes = await recorder?.finish() ?? []
                // Only now: iOS may take the file away.
                self.lock.withLock { self.state.files }.forEach { $0.close() }
                self.answer { $0.outcomes = outcomes }
            }
        }
    }

    private func answer(_ change: (inout State) -> Void) {
        let waiting = lock.withLock {
            change(&state)
            defer { state.waiting = [] }
            return state.waiting
        }
        waiting.forEach { $0.send(true) }
    }

    private func answered(_ isDone: @escaping (State) -> Bool) async -> Bool {
        let deadline = DispatchTime.now() + Self.patience
        while !lock.withLock({ isDone(state) }) {
            let inTime = await withCheckedContinuation { continuation in
                let reply = Reply<Bool>(continuation)
                let isLate = lock.withLock {
                    if isDone(state) { return true }
                    state.waiting.append(reply)
                    return false
                }
                if isLate { return reply.send(true) }
                DispatchQueue.global().asyncAfter(deadline: deadline) { reply.send(false) }
            }
            if !inTime { return false }
        }
        return true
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
