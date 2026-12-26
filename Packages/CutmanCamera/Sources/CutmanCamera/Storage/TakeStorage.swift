import Foundation
import Observation

/// «File», for the screen and for the camera: the drives, the chosen
/// place, what to say before and during a take.
@MainActor
@Observable
public final class TakeStorage {
    public private(set) var drives: [ExternalDrive] = []
    public private(set) var access: DriveAccess
    /// Not in the presets.
    public var target: SaveTarget
    /// The ids of those that do not answer: no take waits for them.
    public private(set) var busy: Set<String> = []
    /// Those that refuse every file, by id, and what iOS says of them. Until
    /// they are unplugged.
    public private(set) var notWritable: [String: DriveVolume] = [:]
    /// Measured this time the drive was connected, by its id.
    public private(set) var speeds: [String: DriveSpeed] = [:]
    /// The drive being measured.
    public private(set) var testing: String?
    /// About the take that runs, or the last one; cleared by the next.
    public private(set) var takeNotice: StorageNotice?
    /// How the file of an earlier take ended, when the drive closed it after
    /// the next one had begun.
    public private(set) var earlierNotice: StorageNotice?
    /// Until every file on the drive is closed, whatever else happens.
    public var closingNotice: StorageNotice? { closing.isEmpty ? nil : .stillWriting }
    /// What the take that runs, or the last one, writes and where.
    public var takePlan: TakePlan? { current?.plan }
    /// The chosen drive did not open for the last start. Until the next one,
    /// or until it is plugged in again.
    public var isDriveShut: Bool { shut != nil && shut == target.driveID }
    private var shut: String?
    /// The takes whose file on the drive is late.
    private var closing: Set<UUID> = []
    /// The files closed on a drive since `takeDriveWord`.
    private var ends: [DriveWord.End] = []

    public let isSupported: Bool
    @ObservationIgnored private let provider: any DriveProviding
    @ObservationIgnored var speedTest: DriveSpeedTest
    /// Measured, or impossible to: not again until it is plugged in again.
    @ObservationIgnored private var tried: Set<String> = []
    /// Tried with an empty file, whatever came of it: the same.
    @ObservationIgnored private var checked: Set<String> = []
    /// How many times a drive went away: an answer from before says nothing.
    @ObservationIgnored private var departures = 0
    @ObservationIgnored private var listening: Task<Void, Never>?
    /// The write check or the speed test: one at a time.
    @ObservationIgnored private var test: (id: String, run: Task<Void, Never>, end: Later<Bool>)?
    /// How many are at work on the videos there (`useVideos`).
    @ObservationIgnored private var videoUses = 0
    /// A drive may take its time to say how much is free: its own queue, and
    /// one question at a time.
    @ObservationIgnored private let asking = DispatchQueue(label: "cutman.camera.drives", qos: .utility)
    @ObservationIgnored private var isAsking = false
    @ObservationIgnored private var asksAgain = false
    /// The take that runs, or the last one, and how its second file stopped.
    @ObservationIgnored private var current: (id: UUID, plan: TakePlan, hasBegun: Bool, isOver: Bool)?
    @ObservationIgnored private(set) var secondStop: SecondFile.Stop?
    /// The takes whose stop was said.
    @ObservationIgnored private var toldStops: Set<UUID> = []
    /// A drive appeared: the files cut there can be looked at now
    /// (`RecordingStore.recoverFromDrives`).
    @ObservationIgnored public var driveAppeared: (@MainActor () -> Void)?
    /// A take has closed its file on a drive (`DriveShelf.rememberNew`).
    @ObservationIgnored public var driveFileClosed: (@MainActor () -> Void)?

    /// - Parameter folder: on the phone, for what the speed test writes down.
    public init(drives provider: any DriveProviding, folder: URL, target: SaveTarget = .gallery) {
        self.provider = provider
        self.target = target
        isSupported = provider.isSupported
        access = provider.access
        speedTest = DriveSpeedTest(drives: provider, folder: folder)
        let changes = provider.changes()
        listening = Task { [weak self] in
            for await _ in changes {
                guard let self else { return }
                self.refresh()
            }
        }
        refresh()
    }

    deinit { listening?.cancel() }

    /// The free space changes by itself: also at every `tick` of the camera.
    /// Never waits for a drive: until it answers, the last list stays.
    public func refresh() {
        if access != provider.access { access = provider.access }
        guard !isAsking else {
            asksAgain = true
            return
        }
        isAsking = true
        asking.async { [provider, weak self] in
            let now = provider.drives
            Task { @MainActor in self?.answered(now) }
        }
    }

    private func answered(_ now: [ExternalDrive]) {
        isAsking = false
        let before = Set(drives.map(\.id))
        if now != drives { drives = now }
        for id in before.subtracting(now.map(\.id)) {
            speeds[id] = nil
            notWritable[id] = nil
            tried.remove(id)
            checked.remove(id)
            departures += 1
        }
        let new = Set(now.map(\.id)).subtracting(before)
        if let id = shut, new.contains(id) { shut = nil }
        if !new.isEmpty { driveAppeared?() }
        if asksAgain {
            asksAgain = false
            refresh()
        }
    }

    /// «Consenti il disco esterno». Once refused, only iOS's Settings change it.
    public func allowDrives() async {
        _ = await provider.requestAccess()
        refresh()
    }

    /// The chosen drive, if it is connected.
    public var drive: ExternalDrive? { target.driveID.flatMap { id in drives.first { $0.id == id } } }

    // MARK: - Before a take

    public func plan(_ format: FileFormat, _ now: SaveConditions) -> TakePlan {
        TakePlan(
            format: format, target: target, now: now, drives: drives, busy: busy, notWritable: Set(notWritable.keys),
            speeds: speeds, access: access)
    }

    /// What to say before recording; `nil` = all as chosen.
    public func notice(for plan: TakePlan, _ resolution: VideoResolution, fps: Int) -> StorageNotice? {
        if let notice = plan.notice { return notice }
        guard plan.second?.isOnDrive == true, case .proRes(let kind)? = plan.second?.format.codec, let id = drive?.id
        else { return nil }
        return speeds[id]?.refusal(kind, resolution, fps: fps).map { .tooSlowForProRes($0) }
    }

    /// Until the take must stop: the shorter of the phone and the drive.
    /// - Parameter stopped: how the second file of this take did.
    /// - Returns: infinity when nobody can tell.
    public func minutesLeft(
        _ plan: TakePlan, freeBytes: Int64, rates: FormatRates, recordedMinutes: Double = 0,
        stopped: SecondFile.Stop? = nil
    ) -> Double {
        let phone = plan.phoneSpace(freeBytes: freeBytes, rates: rates, stopped: stopped)
            .minutesLeft(recordedMinutes: recordedMinutes)
        // A full drive ends its own file only: the take stops for it when it
        // has no other.
        guard plan.main == nil, let drive = plan.driveSpace(of: drive, rates: rates) else { return phone }
        return min(phone, drive.minutesLeft())
    }

    // MARK: - Tests of the drive

    /// Never while recording, nor while a file is being closed, nor while the
    /// videos there are read or deleted: it would measure those too. Who asks
    /// (`CameraController.tick`) asks again.
    private var canTest: Bool { test == nil && closing.isEmpty && !isInUse && videoUses == 0 }

    /// `DriveShelf` is about to read, play or delete: no test from here to
    /// `videosDone`. Returns when the one at work is over.
    /// - Parameter isUrgent: the operator waits: the speed test is stopped, and
    ///   made again later.
    func useVideos(isUrgent: Bool) async {
        videoUses += 1
        guard let test else { return }
        if isUrgent { test.run.cancel() }
        // A drive that hangs does not hold the operator here too.
        _ = await test.end.get(within: isUrgent ? TakeRecorder.moment : nil)
    }

    func videosDone() { videoUses -= 1 }

    /// Finds out whether the chosen drive takes files, once for every time it
    /// is plugged in.
    public func checkIfNeeded() async {
        guard canTest, access == .granted, let id = drive?.id, checked.insert(id).inserted else { return }
        let (check, before) = (speedTest.writeCheck, departures)
        await run(on: id) { [weak self] in
            let answer = await Blocking.run { check.run(on: id) }
            self?.checked(id, answer, before)
        }
    }

    private func checked(_ id: String, _ answer: DriveWriteCheck.Answer, _ before: Int) {
        // It may be another drive by now, or the same formatted meanwhile.
        guard departures == before else {
            checked.remove(id)
            return
        }
        if case .notWritable(let volume) = answer { notWritable[id] = volume }
    }

    /// Measures the chosen drive, once, when ProRes goes there.
    public func measureIfNeeded(for plan: TakePlan) async {
        guard canTest, plan.second?.isOnDrive == true, plan.second?.format.isProRes == true, let id = drive?.id,
            tried.insert(id).inserted
        else { return }
        testing = id
        await run(on: id) { [weak self, speedTest] in
            let result: Result<DriveSpeed, any Error>
            do { result = .success(try await speedTest.run(on: id)) } catch { result = .failure(error) }
            self?.measured(id, result)
        }
    }

    private func run(on id: String, _ work: @escaping @MainActor () async -> Void) async {
        let end = Later<Bool>()
        let run = Task { [weak self] in
            await work()
            self?.test = nil
            self?.busy.remove(id)
            // Its file is gone: the free space is right again.
            self?.refresh()
            end.set(true)
        }
        test = (id, run, end)
        await run.value
    }

    private func measured(_ id: String, _ result: Result<DriveSpeed, any Error>) {
        testing = nil
        switch result {
        case .success(let speed): if drives.contains(where: { $0.id == id }) { speeds[id] = speed }
        // For a take: measured after it.
        case .failure(is CancellationError): tried.remove(id)
        case .failure: break
        }
    }

    /// Returns when the drive is free, or is known not to answer.
    func stopTesting() async {
        guard let test, !busy.contains(test.id) else { return }
        test.run.cancel()
        guard await test.end.get(within: TakeRecorder.moment) == nil, self.test?.id == test.id else { return }
        busy.insert(test.id)
    }

    // MARK: - The take

    /// The files of a take about to start, as the drives are now.
    func take(
        _ format: FileFormat, _ now: SaveConditions, settings: CameraSettings, rates: FormatRates, rotation: Int = 0,
        store: RecordingStore, date: @escaping @Sendable () -> Date = Date.init
    ) async -> Take {
        let known = notWritable.keys
        await stopTesting()
        let plan = plan(format, now)
        let id = UUID()
        current = (id, plan, hasBegun: false, isOver: false)
        secondStop = nil
        shut = nil
        earlierNotice = nil
        takeNotice = plan.waitsForDrive ? .openingDrive : nil
        // Shown nowhere until now: it was found out here.
        switch plan.notice {
        case .driveNotReady(.busy, _): takeNotice = plan.notice
        case .driveNotReady(.notWritable, _) where known != notWritable.keys: takeNotice = plan.notice
        default: break
        }
        return Take(
            plan: plan, store: store, drives: provider, settings: settings, rates: rates, rotation: rotation,
            now: date, id: id,
            secondStopped: { [weak self] stop in Task { @MainActor in self?.stopped(stop, plan, id) } },
            standardMissing: { [weak self] hasOther in
                Task { @MainActor in self?.standardMissing(kept: hasOther ? plan.second?.format : nil, id) }
            })
    }

    /// The camera writes.
    func began() {
        current?.hasBegun = true
        if takeNotice == .openingDrive { takeNotice = nil }
    }

    func didNotBegin(_ take: Take) {
        current?.isOver = true
        // It left no file: why may come later, and is not news of a take.
        toldStops.insert(take.id)
        guard take.plan.waitsForDrive else { return }
        takeNotice = .driveDidNotOpen
        if case .drive(let id, _)? = take.plan.second?.place { shut = id }
    }

    /// The take is over. Its file on the drive may still be open: `closed`.
    func ended(_ take: Take, _ outcome: TakeRecorder.Outcome) {
        current?.isOver = true
        if outcome.late == nil {
            if take.plan.second?.isOnDrive == true {
                ends.append(.init(outcome.stopped?.cause, isLate: false))
                driveFileClosed?()
            }
            tell(take, outcome)
        } else if take.plan.second?.isOnDrive == true, outcome.stopped?.cause != .disconnected {
            closing.insert(take.id)
        }
    }

    /// The second file that was late is closed.
    func closed(_ take: Take, _ outcome: TakeRecorder.Outcome) {
        closing.remove(take.id)
        if take.plan.second?.isOnDrive == true {
            ends.append(.init(outcome.stopped?.cause, isLate: true))
            driveFileClosed?()
        }
        tell(take, outcome)
    }

    // MARK: - May the drive be unplugged

    private var isInUse: Bool { current.map { !$0.isOver && $0.plan.second?.isOnDrive == true } ?? false }

    /// Now. The start of a take that has no plan yet is for the caller.
    public var driveWord: DriveWord? {
        DriveWord.now(isClosing: !closing.isEmpty, isInUse: isInUse, ends: ends)
    }

    /// Once, when nothing is left there: that the drive is free.
    public func takeDriveWord() -> DriveWord? {
        guard closing.isEmpty, !isInUse, !ends.isEmpty else { return nil }
        defer { ends = [] }
        return driveWord
    }

    /// It was taken, and nobody could read it.
    public func putBack(_ word: DriveWord) { ends.insert(.init(word == .free ? .failed : nil, isLate: true), at: 0) }

    private func tell(_ take: Take, _ outcome: TakeRecorder.Outcome) {
        if let stop = outcome.stopped { return stopped(stop, take.plan, take.id) }
        guard let second = take.plan.second, outcome.dropped > 0 else { return }
        let lost = StorageNotice.framesLost(outcome.dropped, second.format)
        if take.id != current?.id {
            earlierNotice = lost
        } else if takeNotice == nil {
            takeNotice = lost
        }
    }

    private func stopped(_ stop: SecondFile.Stop, _ plan: TakePlan, _ id: UUID) {
        guard let second = plan.second else { return }
        // By now the notices may be of another take.
        guard id == current?.id else {
            if toldStops.insert(id).inserted {
                earlierNotice = .secondStopped(stop.cause, second.format, seconds: stop.seconds, goesOn: false)
            }
            return
        }
        refresh()
        // It never opened, and nothing was recorded: `didNotBegin` says so.
        guard current?.hasBegun == true || !plan.waitsForDrive else { return }
        secondStop = stop
        toldStops.insert(id)
        takeNotice = .secondStopped(
            stop.cause, second.format, seconds: stop.seconds, goesOn: plan.main != nil && current?.isOver == false)
    }

    private func standardMissing(kept: FileFormat?, _ id: UUID) {
        if id == current?.id { takeNotice = .standardMissing(kept: kept) }
    }
}

#if DEBUG
    extension TakeStorage {
        /// For the fixtures: as if both tests had just run, without their files.
        public func pretend(_ speed: DriveSpeed, of id: String) {
            checked.insert(id)
            tried.insert(id)
            speeds[id] = speed
        }

        /// The last take lost these.
        public func pretend(lost frames: Int) { takeNotice = .framesLost(frames, .log) }
    }
#endif
