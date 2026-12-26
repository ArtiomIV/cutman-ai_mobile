import CoreMedia
import Foundation

@testable import CutmanCamera

extension CameraCapabilities {
    /// A 5x up to 60 fps and a 1x up to 120.
    static var twoLenses: CameraCapabilities {
        func lens(_ id: String, _ zoom: Double, _ top: Double) -> LensCapability {
            LensCapability(
                id: id, zoom: zoom,
                formats: [
                    FormatCapability(
                        resolution: .uhd4K, frameRates: [1...top], iso: 50...3200, exposure: 0.0001...1,
                        stabilization: [.off, .standard])
                ])
        }
        return CameraCapabilities(lenses: [lens("tele", 5, 60), lens("wide", 1, 120)])
    }
}

/// Opens once; whoever waits goes on then.
final class Latch: @unchecked Sendable {
    // @unchecked: every member is touched only under `lock`.
    private let lock = NSLock()
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func open() {
        let all = lock.withLock {
            isOpen = true
            defer { waiting = [] }
            return waiting
        }
        all.forEach { $0.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let now = lock.withLock {
                if !isOpen { waiting.append(continuation) }
                return isOpen
            }
            if now { continuation.resume() }
        }
    }
}

/// The phone's camera, without one: it does what the test sets.
final class FakeDriver: CaptureDriving, @unchecked Sendable {
    // @unchecked: the mutable members are touched only under `lock`.
    enum Start { case works, failsBeforeTheFile, failsAfterTheFile }
    /// How the file ends: closed; not one frame; not closed, with something on
    /// disk; not closed, with nothing on disk.
    enum End: CaseIterable { case closed, empty, failed, missing }

    private let lock = NSLock()
    let capabilities: CameraCapabilities
    let events: AsyncStream<CaptureEvent>
    private let send: AsyncStream<CaptureEvent>.Continuation
    private var log: [String] = []
    private var url: URL?
    private var lutOn = false
    private var films = 0
    private var recorder: TakeRecorder?
    private var closingLog: Latch?
    private var canApply = true
    private var values: CameraReadout?
    private var setups: [PreviewSetup] = []
    private var isMetering = false
    private var sound: [AudioLevel] = []
    private var state = (start: Start.works, end: End.closed, stabilization: StabilizationMode.standard)
    private var latches: (configuring: Latch?, opening: Latch?, closing: Latch?, reading: Latch?) = (nil, nil, nil, nil)
    private var read = 0

    init(_ capabilities: CameraCapabilities) {
        self.capabilities = capabilities
        (events, send) = AsyncStream.makeStream()
    }

    var calls: [String] { lock.withLock { log } }
    /// How many of the next `configure` and `start` fail, and with what.
    var failing: (configures: Int, starts: Int) {
        get { lock.withLock { toFail } }
        set { lock.withLock { toFail = newValue } }
    }
    static let error = NSError(domain: "AVFoundationErrorDomain", code: -11819)
    private var toFail = (configures: 0, starts: 0)
    /// iOS says it while the next `start` is going on, which ends well.
    var saysOnStart: CaptureEvent? {
        get { lock.withLock { said } }
        set { lock.withLock { said = newValue } }
    }
    private var said: CaptureEvent?
    /// The input of the microphone cannot be made.
    var isDeaf: Bool { get { lock.withLock { deaf } } set { lock.withLock { deaf = newValue } } }
    private var deaf = false
    var lacksH264: Bool { get { lock.withLock { noH264 } } set { lock.withLock { noH264 = newValue } } }
    private var noH264 = false
    /// Whether each `configure` asked for the microphone.
    var microphones: [Bool] { lock.withLock { heard } }
    private var heard: [Bool] = []
    var hasLUT: Bool { lock.withLock { lutOn } }
    private var used: CameraSettings?
    /// What `configure` was given last.
    var configured: CameraSettings? { lock.withLock { used } }
    /// The same, or `apply`.
    var given: CameraSettings? { lock.withLock { last } }
    private var last: CameraSettings?
    var isRecording: Bool { lock.withLock { url != nil } }
    var starts: Start { get { lock.withLock { state.start } } set { lock.withLock { state.start = newValue } } }
    var ends: End { get { lock.withLock { state.end } } set { lock.withLock { state.end = newValue } } }
    var stabilization: StabilizationMode {
        get { lock.withLock { state.stabilization } }
        set { lock.withLock { state.stabilization = newValue } }
    }
    /// More than 0 = real files, of so many frames each, by the real writers.
    var framesToFilm: Int { get { lock.withLock { films } } set { lock.withLock { films = newValue } } }
    /// The second file of the phone is closed only when this opens.
    var lateLog: Latch? {
        get { lock.withLock { closingLog } }
        set { lock.withLock { closingLog = newValue } }
    }
    private var written = RecordedFile(
        url: URL(fileURLWithPath: "/"), seconds: 60, bytes: 300_000_000, frames: 1800, dropped: 0)
    /// What a take that ends well leaves.
    var whole: RecordedFile { get { lock.withLock { written } } set { lock.withLock { written = newValue } } }
    /// How long a drive may take to open the only file.
    private var seconds = SecondFile.patience
    var patience: Double { get { lock.withLock { seconds } } set { lock.withLock { seconds = newValue } } }
    /// Off = a camera that knows only `configure`.
    var applies: Bool { get { lock.withLock { canApply } } set { lock.withLock { canApply = newValue } } }
    var now: CameraReadout? { get { lock.withLock { values } } set { lock.withLock { values = newValue } } }
    /// `configure`, `startRecording` and `stopRecording` wait for these.
    var configuring: Latch? {
        get { lock.withLock { latches.configuring } }
        set { lock.withLock { latches.configuring = newValue } }
    }
    var opening: Latch? { get { lock.withLock { latches.opening } } set { lock.withLock { latches.opening = newValue } } }
    var closing: Latch? { get { lock.withLock { latches.closing } } set { lock.withLock { latches.closing = newValue } } }

    /// `readout` waits for this one.
    var reading: Latch? { get { lock.withLock { latches.reading } } set { lock.withLock { latches.reading = newValue } } }
    var readoutsAsked: Int { lock.withLock { read } }

    func emit(_ event: CaptureEvent) { send.yield(event) }

    func configure(lens id: String, settings: CameraSettings, fps: Int, audio: Bool) async throws -> ActiveCapture {
        if let configuring {
            lock.withLock { log.append("configuring") }
            await configuring.wait()
        }
        let fails = lock.withLock {
            log.append("\(id) \(fps)")
            (used, last) = (settings, settings)
            heard.append(audio)
            defer { toFail.configures = max(0, toFail.configures - 1) }
            return toFail.configures > 0
        }
        if fails { throw Self.error }
        var active = ActiveCapture(
            lensID: id, fps: fps, resolution: settings.resolution,
            stabilization: fps > 60 ? .off : settings.stabilization, hasAudio: audio && !isDeaf)
        active.lacksH264 = lacksH264
        if audio, isDeaf { active.microphoneCauses = ErrorCause.chain(CaptureError.noMicrophone) }
        return active
    }
    func start() async throws {
        let (fails, event) = lock.withLock {
            log.append("start")
            defer { (toFail.starts, said) = (max(0, toFail.starts - 1), nil) }
            return (toFail.starts > 0, said)
        }
        if let event {
            emit(event)
            try? await Task.sleep(for: .milliseconds(30))
        }
        if fails { throw CaptureError.notRunning }
    }
    /// The session runs and gives nothing.
    var isBlind: Bool { get { lock.withLock { blind } } set { lock.withLock { blind = newValue } } }
    private var blind = false
    /// `hasFrames` waits for this one.
    var seeing: Latch? { get { lock.withLock { sight } } set { lock.withLock { sight = newValue } } }
    private var sight: Latch?
    func hasFrames() async -> Bool {
        if let seeing {
            lock.withLock { log.append("looking") }
            await seeing.wait()
        }
        return !isBlind
    }
    func reset() async { lock.withLock { log.append("reset") } }
    func audioRoute() async -> [String] { ["in MicrophoneBuiltIn"] }
    func stop() async { lock.withLock { log.append("stop") } }
    func setLUT(_ table: CubeLUT?, intensity: Float, inVideo: Bool) throws { lock.withLock { lutOn = table != nil } }
    func startRecording(rotation: Int, take: Take) async throws {
        lock.withLock { log.append("opening") }
        await opening?.wait()
        if starts == .failsBeforeTheFile { throw CaptureError.notSupported }
        if framesToFilm > 0 { return try await film(take) }
        guard let main = take.plan.main else { throw CaptureError.noFile }
        let file = try take.newMain(main)
        if starts == .failsAfterTheFile { throw MovieWriterError.cannotStart("encoder") }
        if ends != .missing { try Data([1]).write(to: file) }
        lock.withLock {
            url = file
            log.append("record \(rotation)")
        }
    }
    private func film(_ take: Take) async throws {
        let recorder = try TakeRecorder(take) { _ in .init(width: 640, height: 360, fps: 30, rotation: 0, audio: nil) }
        guard await recorder.opened(within: patience) else {
            _ = await recorder.finish()
            throw CaptureError.noFile
        }
        let standard = try frame([0.5, 0.5, 0.5])
        let isHDR = take.plan.second?.format.colour == .hdr
        let original = try isHDR ? hlgFrame([0.38, 0.38, 0.38]) : logFrame([0.49, 0.49, 0.49])
        for index in 0..<framesToFilm {
            while !recorder.isReady { try await Task.sleep(for: .milliseconds(2)) }
            try recorder.append(
                standard: standard, original: original, at: CMTime(value: CMTimeValue(index), timescale: 30))
        }
        lock.withLock { self.recorder = recorder }
    }
    func stopRecording() async -> TakeRecorder.Outcome {
        let filmed = lock.withLock {
            defer { recorder = nil }
            return recorder
        }
        if let filmed {
            var outcome = await filmed.finish()
            guard let lateLog else { return outcome }
            let log = TakeRecorder.Outcome(phone: [outcome.phone.removeLast()])
            outcome.late = .init(
                seconds: 1.5,
                end: Task {
                    await lateLog.wait()
                    return log
                })
            return outcome
        }
        let running = lock.withLock {
            defer { url = nil }
            return url
        }
        guard let file = running else { return .init() }
        lock.withLock { log.append("closing") }
        await closing?.wait()
        lock.withLock { log.append("closed") }
        var done = whole
        done.url = file
        switch ends {
        case .closed: return .init(phone: [.init(url: file, result: .success(done))])
        case .empty: return .init(phone: [.init(url: file, result: .failure(MovieWriterError.empty))])
        case .failed, .missing: return .init(phone: [.init(url: file, result: .failure(MovieWriterError.failed("disk")))])
        }
    }
    func setZoom(_ factor: Double) async -> Double {
        lock.withLock { log.append("zoom") }
        return min(factor, 10)
    }
    func focus(at point: SIMD2<Double>?, locked: Bool) async { lock.withLock { log.append("focus") } }
    func apply(_ settings: CameraSettings) async -> Bool {
        lock.withLock {
            if canApply {
                log.append("apply")
                last = settings
            }
            return canApply
        }
    }
    /// Every `setPreview`, in order.
    var previews: [PreviewSetup] { lock.withLock { setups } }
    func setPreview(_ setup: PreviewSetup) { lock.withLock { setups.append(setup) } }
    var metering: Bool { lock.withLock { isMetering } }
    var levels: [AudioLevel] { get { lock.withLock { sound } } set { lock.withLock { sound = newValue } } }
    func setAudioMeter(_ on: Bool) { lock.withLock { isMetering = on } }
    func audioLevels() -> [AudioLevel] { metering ? levels : [] }
    func readout() async -> CameraReadout? {
        lock.withLock { read += 1 }
        await reading?.wait()
        return now
    }
    func activeStabilization() async -> StabilizationMode { stabilization }
    func captureRotation() async -> Int? { 90 }
}

/// What is outside the package: memory, space, queue.
final class Outside: @unchecked Sendable {
    // @unchecked: every member is touched only under `lock`.
    private let lock = NSLock()
    private var data: Data?
    private var free: Int64 = 500_000_000_000
    private var handed: [StoredRecording] = []
    private var aside: [Data] = []
    private var copying: Latch?
    /// Of the phone; `nil` = it does not say.
    private var total: Int64?
    var totalBytes: Int64? { get { lock.withLock { total } } set { lock.withLock { total = newValue } } }
    var saved: Data? { get { lock.withLock { data } } set { lock.withLock { data = newValue } } }
    var freeBytes: Int64 { get { lock.withLock { free } } set { lock.withLock { free = newValue } } }
    var recorded: [StoredRecording] { lock.withLock { handed } }
    var keptAside: [Data] { lock.withLock { aside } }
    /// The gallery copy waits for this.
    var copy: Latch? { get { lock.withLock { copying } } set { lock.withLock { copying = newValue } } }
    private func add(_ items: [StoredRecording]) { lock.withLock { handed += items } }
    private func keep(_ data: Data) { lock.withLock { aside.append(data) } }

    var environment: CameraEnvironment { environment(library: nil) }

    func environment(library: LUTLibrary?) -> CameraEnvironment {
        CameraEnvironment(
            load: { self.saved }, save: { self.saved = $0 }, freeBytes: { self.freeBytes },
            lut: { BuiltInLUT(rawValue: $0)?.table },
            recorded: {
                self.add($0)
                await self.copy?.wait()
            }, keepAside: { self.keep($0) }, library: library, totalBytes: { self.totalBytes })
    }
}
