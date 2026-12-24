import Foundation
import Observation

/// What the controller needs from outside the package.
public struct CameraEnvironment: Sendable {
    /// Reads and writes the presets and the rest (`CameraMemory`).
    public var load: @Sendable () -> Data?
    public var save: @Sendable (Data) -> Void
    public var freeBytes: @Sendable () -> Int64?
    /// A LUT by id: built in or imported. `nil` = deleted.
    public var lut: @Sendable (String) -> CubeLUT?
    /// Closed recordings, in order: to the queue and to the gallery.
    public var recorded: @Sendable ([StoredRecording]) async -> Void
    /// Saved data that cannot be read, kept somewhere before it is written over.
    public var keepAside: @Sendable (Data) -> Void
    public var now: @Sendable () -> Date

    public init(
        load: @escaping @Sendable () -> Data?, save: @escaping @Sendable (Data) -> Void,
        freeBytes: @escaping @Sendable () -> Int64?, lut: @escaping @Sendable (String) -> CubeLUT?,
        recorded: @escaping @Sendable ([StoredRecording]) async -> Void,
        keepAside: @escaping @Sendable (Data) -> Void = { _ in }, now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.load = load
        self.save = save
        self.freeBytes = freeBytes
        self.lut = lut
        self.recorded = recorded
        self.keepAside = keepAside
        self.now = now
    }
}

/// What the camera remembers between launches.
struct CameraMemory: Codable, Equatable {
    var book = PresetBook()
    var lensID: String?
    var galleryCopy = true
    /// Measured bytes per minute, by `CameraController.rateKey`.
    var measured: [String: Int64] = [:]
}

extension CameraMemory {
    /// See `TolerantDecoding.swift`. A book that cannot be read is an error:
    /// the presets are the operator's work, never replaced by empty ones.
    init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        book = try saved.decode(PresetBook.self, forKey: .book)
        lensID = saved.tolerant(.lensID, nil)
        galleryCopy = saved.tolerant(.galleryCopy, true)
        measured = saved.readable(.measured)
    }

    /// - Returns: the memory, `nil` when it cannot be read; `isWhole` = no
    ///   preset was left out.
    static func read(_ data: Data) -> (memory: CameraMemory?, isWhole: Bool) {
        guard let memory = try? JSONDecoder().decode(CameraMemory.self, from: data) else { return (nil, false) }
        let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let presets = (raw?["book"] as? [String: Any])?["presets"]
        return (memory, presets == nil || (presets as? [Any])?.count == memory.book.presets.count)
    }
}

/// How the last recording ended: what the screen says about it.
public struct ClosedRecording: Sendable, Equatable {
    public enum Problem: Sendable, Equatable {
        /// Not one frame: there is no video.
        case empty
        /// At least one file cannot be played. It is not sent nor copied.
        case damaged
    }

    /// Of the files that can be played.
    public var seconds: Double
    /// How many files are saved and handed over.
    public var files: Int
    /// `nil` = the operator pressed stop.
    public var cause: InterruptionCause?
    public var problem: Problem?

    public init(seconds: Double, files: Int, cause: InterruptionCause? = nil, problem: Problem? = nil) {
        self.seconds = seconds
        self.files = files
        self.cause = cause
        self.problem = problem
    }
}

/// Everything the camera screen shows and does; the screen only draws it.
@MainActor
@Observable
public final class CameraController {
    public private(set) var state = RecordingState.off
    public private(set) var book = PresetBook()
    public private(set) var lensID = ""
    public private(set) var active: ActiveCapture?
    /// Why the rate in use is lower than the wanted one.
    public private(set) var frameRateLimit: FrameRateLimit?
    public private(set) var heat = HeatLevel.normal
    public private(set) var space = SpaceBudget.Level.enough
    public private(set) var recordingSince: Date?
    public private(set) var zoom = 1.0
    public private(set) var isFocusLocked = false
    /// The LUT in use was deleted: recording goes on without it.
    public private(set) var isLUTMissing = false
    public private(set) var galleryCopy = true
    /// What iOS really turned on; `nil` until known.
    public private(set) var activeStabilization: StabilizationMode?
    /// iOS holds the camera now: «Riprendi» cannot work yet.
    public private(set) var isSessionInterrupted = false
    /// Set at every end of a recording, cleared by `record()`.
    public private(set) var lastClosed: ClosedRecording?
    /// `record()` could not open the file or the encoder; cleared by the next one.
    public private(set) var startFailed = false

    public let capabilities: CameraCapabilities
    /// The highest rate with a LUT on every frame; from the measures (§ 8.1).
    public var lutFrameRateLimit: Int?

    @ObservationIgnored private let driver: any CaptureDriving
    @ObservationIgnored private let store: RecordingStore
    @ObservationIgnored private let environment: CameraEnvironment
    @ObservationIgnored private var memory = CameraMemory()
    @ObservationIgnored private var hasMicrophone = false
    @ObservationIgnored private var wasRecordingCut = false
    @ObservationIgnored private var listening: Task<Void, Never>?
    /// One change of the session at a time, in the order they were asked.
    @ObservationIgnored private var lastChange: Task<Void, Never>?

    public init(driver: any CaptureDriving, store: RecordingStore, environment: CameraEnvironment) {
        self.driver = driver
        self.store = store
        self.environment = environment
        capabilities = driver.capabilities
        if let data = environment.load() {
            let saved = CameraMemory.read(data)
            // Before anything is saved over it: what is lost can be recovered.
            if !saved.isWhole { environment.keepAside(data) }
            memory = saved.memory ?? CameraMemory()
        }
        book = memory.book
        galleryCopy = memory.galleryCopy
        lensID = Self.lens(memory.lensID, in: capabilities)
        let events = driver.events
        listening = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                await self.handle(event)
            }
        }
    }

    deinit { listening?.cancel() }

    /// The remembered lens if this phone has it, else the 1x.
    private static func lens(_ id: String?, in capabilities: CameraCapabilities) -> String {
        if let id, capabilities.lens(id) != nil { return id }
        return capabilities.lenses.min { abs($0.zoom - 1) < abs($1.zoom - 1) }?.id ?? ""
    }

    // MARK: - Opening

    /// The screen appeared, with the permissions already asked.
    public func open(camera: Bool, microphone: Bool) async {
        hasMicrophone = microphone
        guard camera else {
            apply(.failed(.cameraDenied))
            return
        }
        guard !capabilities.lenses.isEmpty else {
            apply(.failed(.noCamera))
            return
        }
        guard await reconfigure() else {
            apply(.failed(.cameraFailed))
            return
        }
        await driver.start()
        checkSpace()
        apply(.opened)
    }

    /// The screen went away: a running recording is closed and kept.
    public func close() async {
        await perform(.closedScreen)
        await driver.stop()
        if state != .off { apply(.closedScreen) }
    }

    /// The rate turned the wanted stabilization off: said on the screen.
    public var isStabilizationOffForRate: Bool {
        guard let active else { return false }
        return book.current.stabilization != .off && active.fps > CameraSettings.topStabilizedFPS
    }

    /// The slow-motion rates bring the phone to `critical` in minutes: there
    /// the recording ends by itself, and does not start again until it cools.
    public var isTooHotForRate: Bool { Self.isTooHot(heat, fps: active?.fps ?? 0) }

    private static func isTooHot(_ heat: HeatLevel, fps: Int) -> Bool {
        heat == .shutdown || heat == .critical && fps > CameraSettings.topStabilizedFPS
    }

    // MARK: - Choices

    public var frameRates: [Int] {
        capabilities.frameRates(lens: lensID, resolution: book.current.resolution, lutLimit: lutLimit)
    }

    /// While recording: only the lenses that have this rate.
    public func canSelect(lens id: String) -> Bool {
        guard state == .recording, let active else { return capabilities.lens(id) != nil }
        return capabilities.canSwitch(to: id, whileRecordingAt: active.fps, resolution: active.resolution)
    }

    /// - Returns: whether the lens is in use now.
    @discardableResult
    public func select(lens id: String) async -> Bool {
        guard canSelect(lens: id) else { return false }
        let before = lensID
        lensID = id
        guard await reconfigure() else {
            lensID = before
            _ = await reconfigure()
            return false
        }
        zoom = 1
        isFocusLocked = false
        remember()
        return true
    }

    /// Changes the settings in use. They are kept at once; a preset is not.
    /// Refused while recording if it would change the size or the rate.
    @discardableResult
    public func change(_ edit: (inout CameraSettings) -> Void) async -> Bool {
        var next = book.current
        edit(&next)
        return await use { $0.current = next }
    }

    /// Any change of the presets (`PresetBook`), with what it does to the camera.
    @discardableResult
    public func use(_ edit: (inout PresetBook) throws -> Void) async rethrows -> Bool {
        let before = book
        var next = book
        try edit(&next)
        if state == .recording || state.isClosing,
            next.current.resolution != before.current.resolution || next.current.wantedFPS != before.current.wantedFPS
                || next.current.stabilization != before.current.stabilization
        {
            return false
        }
        book = next
        if next.current != before.current, state != .off, !state.isUnavailable {
            guard await reconfigure() else {
                book = before
                _ = await reconfigure()
                return false
            }
        }
        remember()
        return true
    }

    public func setGalleryCopy(_ on: Bool) {
        galleryCopy = on
        remember()
        checkSpace()
    }

    public func setZoom(_ factor: Double) async {
        zoom = await driver.setZoom(factor)
    }

    /// A tap (`locked` false) or a long press.
    public func focus(at point: SIMD2<Double>?, locked: Bool) async {
        isFocusLocked = locked
        await driver.focus(at: point, locked: locked)
    }

    // MARK: - Recording

    /// - Parameter rotation: how the phone is held now; it stays to the end.
    public func record(rotation: Int) async {
        guard state == .ready || state.isInterrupted else { return }
        checkSpace()
        guard space != .stop, !isTooHotForRate else { return }
        let store = store
        let wantsCopy = galleryCopy
        let now = environment.now
        apply(.record)
        wasRecordingCut = false
        recordingSince = now()
        do {
            try await driver.startRecording(rotation: rotation, limit: SegmentedRecorder.maxFileBytes) { _ in
                store.movieURL(try store.begin(at: now(), galleryCopy: wantsCopy).id)
            }
        } catch {
            await perform(.interrupted(.failure))
        }
    }

    public func stop() async {
        await perform(.stop)
    }

    /// «Chiudi» on the card of an interruption.
    public func dismissInterruption() {
        if state.isInterrupted { apply(.opened) }
    }

    /// Every second or so while the screen is open.
    public func tick() async {
        checkSpace()
        if space == .stop, state == .recording { await perform(.interrupted(.noSpace)) }
    }

    func handle(_ event: CaptureEvent) async {
        switch event {
        case .interrupted(let cause): await perform(.interrupted(cause))
        // The camera works again. After a recording that was cut the screen
        // keeps saying so: «Riprendi» is the operator's.
        case .interruptionEnded:
            if state.isInterrupted, !wasRecordingCut { apply(.opened) }
        case .pressure(let level):
            heat = level
            if isTooHotForRate { await perform(.interrupted(.heat)) }
        case .recordingFailed: await perform(.interrupted(.failure))
        case .sessionFailed: await perform(.failed(.cameraFailed))
        }
    }

    /// An event that may end a recording: the file is closed and handed over.
    private func perform(_ event: RecordingEvent) async {
        guard apply(event) == .closeFile else { return }
        wasRecordingCut = event != .stop
        let outcomes = await driver.stopRecording()
        var closed: [StoredRecording] = []
        for outcome in outcomes {
            guard let id = UUID(uuidString: outcome.url.deletingPathExtension().lastPathComponent) else { continue }
            switch outcome.result {
            case .success(let file):
                try? store.finish(id)
                if file.seconds >= 10, let active {
                    memory.measured[Self.rateKey(active)] = Int64(Double(file.bytes) / file.seconds * 60)
                }
            case .failure(MovieWriterError.empty):
                store.discardEmpty(id)
                continue
            case .failure:
                // What is on disk may still play: treated as after a crash.
                await store.recoverFailed(id)
            }
            if let item = store.recording(id), item.state == .finished { closed.append(item) }
        }
        recordingSince = nil
        apply(.fileClosed)
        checkSpace()
        remember()
        if !closed.isEmpty { await environment.recorded(closed) }
    }

    @discardableResult
    private func apply(_ event: RecordingEvent) -> RecordingEffect {
        let step = state.applying(event)
        state = step.state
        return step.effect
    }

    // MARK: -

    private var lutLimit: Int? { book.current.lutID == nil ? nil : lutFrameRateLimit }

    /// Gives lens and settings to the camera. Calls queue up: two quick taps
    /// never leave the first one's values on.
    private func reconfigure() async -> Bool {
        let previous = lastChange
        let work = Task { () -> Bool in
            await previous?.value
            return await self.reconfigureNow()
        }
        lastChange = Task { _ = await work.value }
        return await work.value
    }

    private func reconfigureNow() async -> Bool {
        let settings = book.current
        let recording = state == .recording ? active : nil
        guard
            let rate = capabilities.resolve(
                wanted: settings.wantedFPS, lens: lensID, resolution: settings.resolution, lutLimit: lutLimit)
        else { return false }
        // The rate of a recording never moves, whatever the lens allows.
        let fps = recording?.fps ?? rate.fps
        let table = settings.lutID.flatMap(environment.lut)
        do {
            try driver.setLUT(table, intensity: settings.lutIntensity, inVideo: settings.lutInVideo)
            active = try await driver.configure(lens: lensID, settings: settings, fps: fps, audio: hasMicrophone)
        } catch {
            return false
        }
        isLUTMissing = settings.lutID != nil && table == nil
        frameRateLimit = recording == nil ? rate.limit : frameRateLimit
        return true
    }

    private func checkSpace() {
        guard let free = environment.freeBytes() else { return }
        let rate = active.flatMap { memory.measured[Self.rateKey($0)] } ?? active.map(Self.estimate) ?? 1
        // What this recording has written still needs its other copies.
        let pending = recordingSince.map { Int64(Double(rate) * max(0, environment.now().timeIntervalSince($0)) / 60) }
        space = SpaceBudget(freeBytes: free, bytesPerMinute: rate, galleryCopy: galleryCopy)
            .level(pendingBytes: pending ?? 0)
    }

    static func rateKey(_ active: ActiveCapture) -> String { "\(active.resolution.rawValue)-\(active.fps)" }

    /// Until a recording has been measured: 200 MB a minute for 4K 30, in
    /// proportion to the pixels per second.
    static func estimate(_ active: ActiveCapture) -> Int64 {
        let pixels = Double(active.resolution.width * active.resolution.height * active.fps)
        return Int64(200_000_000 * pixels / Double(3840 * 2160 * 30))
    }

    private func remember() {
        memory.book = book
        memory.lensID = lensID
        memory.galleryCopy = galleryCopy
        if let data = try? JSONEncoder().encode(memory) { environment.save(data) }
    }
}

extension RecordingState {
    var isClosing: Bool { if case .closing = self { true } else { false } }
    var isInterrupted: Bool { if case .interrupted = self { true } else { false } }
    var isUnavailable: Bool { if case .unavailable = self { true } else { false } }
}
