import Foundation
import Observation

/// «Dove salvare», for the screen and for the camera: the drives, the chosen
/// place, what to say before and during a take.
@MainActor
@Observable
public final class TakeStorage {
    public private(set) var drives: [ExternalDrive] = []
    public private(set) var access: DriveAccess
    /// Not in the presets.
    public var target: SaveTarget
    /// Measured this time the drive was connected, by its id.
    public private(set) var speeds: [String: DriveSpeed] = [:]
    /// The drive being measured.
    public private(set) var testing: String?
    /// About the take that runs, or the last one; cleared by the next.
    public private(set) var stopNotice: StorageNotice?

    public let isSupported: Bool
    @ObservationIgnored private let provider: any DriveProviding
    @ObservationIgnored var speedTest: DriveSpeedTest
    /// Measured, or impossible to: not again until it is plugged in again.
    @ObservationIgnored private var tried: Set<String> = []
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var test: Task<DriveSpeed, any Error>?
    /// A drive appeared: files cut there, or a Standard still to make, can be
    /// looked at now.
    @ObservationIgnored public var driveAppeared: (@MainActor () -> Void)?

    /// - Parameter folder: on the phone, for what the speed test writes down.
    public init(drives provider: any DriveProviding, folder: URL, target: SaveTarget = .gallery) {
        self.provider = provider
        self.target = target
        isSupported = provider.isSupported
        access = provider.access
        speedTest = DriveSpeedTest(drives: provider, folder: folder)
        drives = provider.drives
        let changes = provider.changes()
        listening = Task { [weak self] in
            for await _ in changes {
                guard let self else { return }
                self.refresh()
            }
        }
    }

    deinit { listening?.cancel() }

    /// The free space changes by itself: also at every `tick` of the camera.
    public func refresh() {
        let before = Set(drives.map(\.id))
        let now = provider.drives
        if now != drives { drives = now }
        if access != provider.access { access = provider.access }
        for id in before.subtracting(now.map(\.id)) {
            speeds[id] = nil
            tried.remove(id)
        }
        if !Set(now.map(\.id)).subtracting(before).isEmpty { driveAppeared?() }
    }

    /// «Consenti la chiavetta». Once refused, only iOS's Settings change it.
    public func allowDrives() async {
        _ = await provider.requestAccess()
        refresh()
    }

    /// The chosen drive, if it is connected.
    public var drive: ExternalDrive? { target.driveID.flatMap { id in drives.first { $0.id == id } } }

    // MARK: - Before a take

    public func conditions(usesRegia: Bool, hasLog: Bool) -> SaveConditions {
        SaveConditions(usesRegia: usesRegia, hasLog: hasLog, hasDrives: isSupported)
    }

    public func plan(_ format: SaveFormat, _ now: SaveConditions) -> TakePlan {
        TakePlan(format: format, target: target, now: now, drives: drives, access: access)
    }

    /// What to say before recording; `nil` = all as chosen.
    public func notice(for plan: TakePlan, _ resolution: VideoResolution, fps: Int) -> StorageNotice? {
        if let notice = plan.notice { return notice }
        guard plan.second?.format == .logProRes, let id = drive?.id else { return nil }
        return speeds[id]?.refusal(resolution, fps: fps).map(StorageNotice.tooSlowForProRes)
    }

    /// The shorter of the phone and the drive.
    public func space(_ plan: TakePlan, freeBytes: Int64, rates: FormatRates, recordedMinutes: Double = 0)
        -> SpaceBudget.Level
    {
        let phone = plan.phoneSpace(freeBytes: freeBytes, rates: rates)
        // A full drive ends its own file only: the take stops for it when it
        // has no other.
        guard plan.main == nil, let drive = plan.driveSpace(of: drive, rates: rates),
            drive.minutesLeft() < phone.minutesLeft(recordedMinutes: recordedMinutes)
        else { return phone.level(recordedMinutes: recordedMinutes) }
        return drive.level()
    }

    // MARK: - Speed

    /// Measures the chosen drive, once, when ProRes goes there. Never while
    /// recording.
    public func measureIfNeeded(for plan: TakePlan) async {
        guard plan.second?.format == .logProRes, let id = drive?.id, testing == nil,
            tried.insert(id).inserted
        else { return }
        testing = id
        let speedTest = speedTest
        let test = Task { try await speedTest.run(on: id) }
        self.test = test
        let result = await test.result
        self.test = nil
        testing = nil
        switch result {
        case .success(let speed): if drives.contains(where: { $0.id == id }) { speeds[id] = speed }
        // For a take: measured after it.
        case .failure(is CancellationError): tried.remove(id)
        case .failure: break
        }
        // Its file is gone: the free space is right again.
        refresh()
    }

    /// Returns when the drive is free.
    public func stopMeasuring() async {
        test?.cancel()
        _ = await test?.result
    }

    // MARK: - The take

    public func take(
        _ plan: TakePlan, settings: CameraSettings, rates: FormatRates, store: RecordingStore,
        now: @escaping @Sendable () -> Date = Date.init
    ) async -> Take {
        await stopMeasuring()
        stopNotice = nil
        return Take(plan: plan, store: store, drives: provider, settings: settings, rates: rates, now: now) {
            [weak self] stop in
            Task { @MainActor in self?.tell(stop, plan) }
        }
    }

    private func tell(_ stop: SecondFile.Stop, _ plan: TakePlan) {
        guard let second = plan.second else { return }
        stopNotice = .secondStopped(stop.cause, second.format, seconds: stop.seconds, goesOn: plan.main != nil)
        refresh()
    }
}
