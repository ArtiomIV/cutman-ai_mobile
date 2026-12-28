import Foundation
import Observation

/// What the controller needs from outside the package.
public struct CameraEnvironment: Sendable {
    /// Reads and writes the presets and the rest (`CameraMemory`).
    public var load: @Sendable () -> Data?
    public var save: @Sendable (Data) -> Void
    public var freeBytes: @Sendable () -> Int64?
    /// Of the phone, all of it; `nil` = not known.
    public var totalBytes: @Sendable () -> Int64?
    /// A LUT by id: built in or imported. `nil` = deleted.
    public var lut: @Sendable (String) -> CubeLUT?
    /// The imported and created LUTs; when given, it answers instead of `lut`.
    public var library: LUTLibrary?
    /// Closed recordings, in order: to the queue and to the gallery.
    public var recorded: @Sendable ([StoredRecording]) async -> Void
    /// Saved data that cannot be read, kept somewhere before it is written over.
    public var keepAside: @Sendable (Data) -> Void
    public var now: @Sendable () -> Date
    /// What becomes of the Standard of the next take.
    public var regia: @MainActor @Sendable () -> RegiaUse
    /// The external drives of the phone.
    public var drives: any DriveProviding
    /// The app is in front, for iOS: only then the camera is tried again.
    public var isInFront: @MainActor @Sendable () -> Bool
    public var journal: CameraJournal?
    /// A phone call is going on, answered: see `callsChanged`.
    public var isInCall: @MainActor @Sendable () -> Bool = { false }

    public init(
        load: @escaping @Sendable () -> Data?, save: @escaping @Sendable (Data) -> Void,
        freeBytes: @escaping @Sendable () -> Int64?, lut: @escaping @Sendable (String) -> CubeLUT?,
        recorded: @escaping @Sendable ([StoredRecording]) async -> Void,
        keepAside: @escaping @Sendable (Data) -> Void = { _ in }, now: @escaping @Sendable () -> Date = Date.init,
        library: LUTLibrary? = nil, regia: @escaping @MainActor @Sendable () -> RegiaUse = { .byItself },
        drives: any DriveProviding = SystemDrives(), isInFront: @escaping @MainActor @Sendable () -> Bool = { true },
        journal: CameraJournal? = nil, totalBytes: @escaping @Sendable () -> Int64? = { nil }
    ) {
        self.totalBytes = totalBytes
        self.load = load
        self.save = save
        self.freeBytes = freeBytes
        self.lut = lut
        self.recorded = recorded
        self.keepAside = keepAside
        self.now = now
        self.library = library
        self.regia = regia
        self.drives = drives
        self.isInFront = isInFront
        self.journal = journal
    }

    /// Reads the disk the first time: never from the main actor.
    func table(_ id: String) -> CubeLUT? { library.map { $0.table(id) } ?? lut(id) }

    /// The same, away from whoever asks.
    func loadedTable(_ id: String) async -> CubeLUT? {
        guard let library else { return lut(id) }
        if let ready = library.readyTable(id) { return ready }
        return await Task.detached(priority: .userInitiated) { library.table(id) }.value
    }

    /// Read and not kept, for a tile.
    func passingTable(_ id: String) -> CubeLUT? { library.map { $0.passingTable(id) } ?? lut(id) }
}

/// What the camera remembers between launches.
struct CameraMemory: Codable, Equatable {
    var book = PresetBook()
    var lensID: String?
    /// Until the drives came; still written for an older version.
    var galleryCopy = true
    var target: SaveTarget?
    /// Measured bytes per minute, by `CameraController.rateKey`.
    var measured: [String: Int64] = [:]
    var aids = CameraAids()
}

extension CameraMemory {
    /// See `TolerantDecoding.swift`. A book that cannot be read is an error:
    /// the presets are the operator's work, never replaced by empty ones.
    init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        book = try saved.decode(PresetBook.self, forKey: .book)
        lensID = saved.tolerant(.lensID, nil)
        galleryCopy = saved.tolerant(.galleryCopy, true)
        target = saved.tolerant(.target, nil)
        measured = saved.readable(.measured)
        aids = saved.tolerant(.aids, CameraAids())
    }

    /// - Returns: the memory, `nil` when it cannot be read; `isWhole` = no
    ///   preset was left out.
    static func read(_ data: Data) -> (memory: CameraMemory?, isWhole: Bool) {
        guard let memory = try? JSONDecoder().decode(CameraMemory.self, from: data) else { return (nil, false) }
        let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        // not translated: keys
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
    public private(set) var state = RecordingState.off {
        // Some of what the screen adds waits while a file is being written.
        didSet { if state != oldValue { showPreview() } }
    }
    public private(set) var book = PresetBook()
    public private(set) var lensID = ""
    public private(set) var active: ActiveCapture?
    /// Why the rate in use is lower than the wanted one.
    public private(set) var frameRateLimit: FrameRateLimit?
    public private(set) var heat = HeatLevel.normal
    public private(set) var space = SpaceBudget.Level.enough
    /// How long it can still record with the format in use; `nil` = not known.
    public private(set) var minutesLeft: Int?
    /// For ProRes on the phone; until the size is known, as a small one.
    public private(set) var phone = PhoneStorage(isLarge: false)
    public private(set) var recordingSince: Date?
    public private(set) var zoom = 1.0
    public private(set) var isFocusLocked = false
    /// The LUT in use was deleted, or its file cannot be read: recording goes
    /// on without it.
    public private(set) var isLUTMissing = false
    /// The app's own, then the imported and created ones.
    public private(set) var luts = LUTItem.builtIn
    /// «File», the drives, and what to say of them.
    public let storage: TakeStorage
    public var galleryCopy: Bool { storage.target == .gallery }
    /// `setAids`.
    public internal(set) var aids = CameraAids()
    /// What iOS really turned on; `nil` until known.
    public private(set) var activeStabilization: StabilizationMode?
    /// iOS holds the camera now: «Riprendi» cannot work yet.
    public private(set) var isSessionInterrupted = false {
        didSet { if !isSessionInterrupted { isHeldForSound = false } }
    }
    /// Somebody else has the sound, a phone call as a rule: the camera films
    /// without it, and takes it back by itself (`bringSoundBack`).
    public private(set) var isMicrophoneTaken = false
    /// Set at every end of a recording, cleared by `record()`.
    public private(set) var lastClosed: ClosedRecording?
    /// `record()` could not open the file or the encoder; cleared by the next
    /// one. `storage.takeNotice` says when it was the drive.
    public private(set) var startFailed = false
    /// Why the camera is not on: the last thing iOS said while it was tried.
    public private(set) var failure: CameraFailure?

    /// Why the last `change`, `use` or `select` answered false; cleared by the next one
    /// and by `fix`.
    public internal(set) var refusal: ChangeRefusal?

    public let capabilities: CameraCapabilities
    /// The highest rate with a LUT on every frame; from the measures (§ 8.1).
    public var lutFrameRateLimit: Int?

    /// The split picture (`CameraController+Compare.swift`).
    var isComparingLUT = false
    var candidate: CubeLUT?
    /// The control being moved, and what it was before.
    var adjusting: (control: ManualControl, before: String)?
    /// The control `beginAdjusting` is asking the camera about; the number
    /// changes when the answer is not wanted any more.
    @ObservationIgnored var adjustAsked: ManualControl?
    @ObservationIgnored var adjustRequest = 0
    /// The recipe to show next, and the one being made (`+Recipe`).
    @ObservationIgnored var wantedRecipe: (recipe: LUTRecipe, lutID: String?)?
    @ObservationIgnored var cooking: Task<Void, Never>?
    @ObservationIgnored var previewRotation = 90
    /// Clockwise degrees of the file being written, or of the next: what a 4:5
    /// keeps of the frame depends on them (`setFileRotation`).
    public private(set) var fileRotation = 90
    /// Nothing over the picture: see `showOnlyPicture`.
    public internal(set) var isOnlyPicture = false
    @ObservationIgnored var shownPreview = PreviewSetup()

    /// What changes many times a second.
    public let live = LiveValues()
    /// The tiles of the LUTs (`makePicture`).
    public let pictures = LUTPictures()

    @ObservationIgnored let driver: any CaptureDriving
    @ObservationIgnored private let store: RecordingStore
    @ObservationIgnored let environment: CameraEnvironment
    @ObservationIgnored private var memory = CameraMemory()
    @ObservationIgnored private var hasMicrophone = false
    /// iOS stopped the whole session because the sound is somebody else's.
    @ObservationIgnored private var isHeldForSound = false
    /// Before each try to have the sound back. Every one that fails takes the
    /// picture away for a moment: a few, then at the next `open`.
    @ObservationIgnored var soundPauses: [Duration] = [.seconds(1), .seconds(3), .seconds(10)]
    @ObservationIgnored private var soundTries = 0
    @ObservationIgnored private var soundBack: Task<Void, Never>?
    /// The interruption on the screen cut a recording: only the operator
    /// closes it.
    @ObservationIgnored private var wasRecordingCut = false
    /// The camera is another session's (`lend`).
    @ObservationIgnored private var isLent = false
    /// The session died: only one made again brings the camera back.
    @ObservationIgnored private var isSessionDown = false
    /// From `open` to `close`, both as soon as they are asked.
    @ObservationIgnored private var isScreenOpen = false
    @ObservationIgnored let retry = CameraRetry()
    /// A try that waits for the app to be in front (`cameToFront`).
    @ObservationIgnored private var isPutOff = false
    @ObservationIgnored private let failures: CameraFailureLog
    @ObservationIgnored private(set) var noting: Task<Void, Never>?
    /// The last one written down since the camera was opened.
    @ObservationIgnored private var noted: CameraFailure?
    /// Since when frames are expected; `nil` = they came.
    @ObservationIgnored private var framesSince: Date?
    /// A session that gives none for so long is dead, whatever it says.
    @ObservationIgnored var frameSeconds = 3.0
    /// `watchValues`: asked for, and going on. The first outlives `close`.
    @ObservationIgnored var wantsValues = false
    @ObservationIgnored var watching: Task<Void, Never>?
    /// The audio levels, while they are on the screen.
    @ObservationIgnored var hearing: Task<Void, Never>?
    /// What the session was last configured for: only a change of these needs
    /// `configure` again.
    @ObservationIgnored private var configured: Configured?
    /// What was chosen when the camera was last set; `nil` = it does not film
    /// what is chosen now.
    @ObservationIgnored private var given: (settings: CameraSettings, lensID: String)?
    /// The colours of its frames.
    @ObservationIgnored private var filmed = VideoColour.rec709
    @ObservationIgnored private var listening: Task<Void, Never>?
    /// The files of the take that runs.
    @ObservationIgnored private var running: Take?
    /// The file being opened (`false` = it could not be), then the files being
    /// closed, then their way to the queue and the gallery.
    @ObservationIgnored private var starting: Task<Bool, Never>?
    @ObservationIgnored private var closing: Task<Void, Never>?
    @ObservationIgnored private var handover: Task<Void, Never>?
    /// The second file of an earlier take, late to close.
    @ObservationIgnored private var late: Later<Bool>?
    /// `open` and `close`, one after the other.
    @ObservationIgnored private var life: Task<Void, Never>?
    /// The length of a file that could not be closed; `nil` = not playable.
    @ObservationIgnored var playableSeconds = RecordingStore.playableSeconds
    /// One change of the session at a time, in the order they were asked.
    @ObservationIgnored private var lastChange: Task<Void, Never>?

    public init(driver: any CaptureDriving, store: RecordingStore, environment: CameraEnvironment) {
        self.driver = driver
        self.store = store
        self.environment = environment
        failures = CameraFailureLog(folder: store.root)
        capabilities = driver.capabilities
        if let data = environment.load() {
            let saved = CameraMemory.read(data)
            // Before anything is saved over it: what is lost can be recovered.
            if !saved.isWhole { environment.keepAside(data) }
            memory = saved.memory ?? CameraMemory()
        }
        book = memory.book
        storage = TakeStorage(
            drives: environment.drives, folder: store.root,
            target: memory.target ?? SaveTarget(galleryCopy: memory.galleryCopy))
        aids = memory.aids
        readLUTs()
        lensID = Self.lens(memory.lensID, in: capabilities)
        let events = driver.events
        listening = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                await self.take(event)
            }
        }
    }

    deinit {
        listening?.cancel()
        soundBack?.cancel()
        watching?.cancel()
        hearing?.cancel()
    }

    private struct Configured: Equatable {
        var lensID: String
        var resolution: VideoResolution
        var fps: Int
        var stabilization: StabilizationMode
        var microphone: Bool
        /// They decide the format of the camera and of its frames.
        var colour: VideoColour
        /// Only in 10 bit: see `LensCatalog.format`.
        var isProRes: Bool
    }

    /// The remembered lens if this phone has it, else the 1x.
    private static func lens(_ id: String?, in capabilities: CameraCapabilities) -> String {
        if let id, capabilities.lens(id) != nil { return id }
        return capabilities.lenses.min { abs($0.zoom - 1) < abs($1.zoom - 1) }?.id ?? ""
    }

    // MARK: - Opening

    /// The screen appeared, with the permissions already asked. Also after
    /// `.unavailable`: it tries again. Returns after the first try: the others
    /// go on by themselves, `off` until the camera is there or they are over.
    public func open(camera: Bool, microphone: Bool) async {
        isScreenOpen = true
        await inOrder { await self.openNow(camera: camera, microphone: microphone) }
    }

    private func openNow(camera: Bool, microphone: Bool) async {
        isLent = false
        hasMicrophone = microphone
        isMicrophoneTaken = false
        soundTries = 0
        soundBack?.cancel()
        retry.restart()
        isPutOff = false
        failure = nil
        noted = nil
        journal?.speak()
        journal?.add("open: camera \(camera), microphone \(microphone)")
        guard camera else {
            apply(.failed(.cameraDenied))
            return
        }
        guard !capabilities.lenses.isEmpty else {
            apply(.failed(.noCamera))
            return
        }
        if state.isUnavailable { apply(.lost) }
        await turnOn(fromScratch: isSessionDown)
    }

    /// The app is in front again: a camera that did not start is tried again.
    public func cameToFront() async {
        guard isPutOff || state == .unavailable(.cameraFailed) else { return }
        await startOver()
    }

    /// At once, and with all the tries.
    private func startOver() async {
        retry.restart()
        isPutOff = false
        apply(.lost)
        await inOrder { if self.canTurnOn { await self.turnOn(fromScratch: true) } }
    }

    private var journal: CameraJournal? { environment.journal }

    private var canTurnOn: Bool {
        isScreenOpen && !isLent && (state == .off || state == .unavailable(.cameraFailed))
    }

    private func turnOn(fromScratch: Bool) async {
        isSessionInterrupted = false
        guard await bringUp(fromScratch: fromScratch), await seesFrames(), await tookEveryChange() else { return lose() }
        failure = nil
        noted = nil
        retry.works(since: environment.now())
        journal?.speak()
        journal?.add(isSessionInterrupted ? "started, held by iOS" : "the camera is on")
        checkSpace()
        apply(.opened)
        followAudio()
        // The panel may have been open since before.
        followValues()
        await readStabilization()
        bringSoundBack()
    }

    /// Lens, format and session. What fails is written down.
    private func bringUp(fromScratch: Bool) async -> Bool {
        if fromScratch { await driver.reset() }
        configured = nil
        guard await reconfigure() else { return false }
        return await startSession()
    }

    /// While it starts, `use` only writes a change down.
    private func tookEveryChange() async -> Bool {
        while !isSessionDown, isScreenOpen, given?.settings != book.current || given?.lensID != lensID {
            guard !isLent, await reconfigure() else { return false }
        }
        return !isSessionDown && isScreenOpen
    }

    private func seesFrames() async -> Bool {
        let end = ContinuousClock.now + .seconds(frameSeconds)
        while !isSessionDown, isScreenOpen {
            // They come when iOS gives the camera back (`tick`).
            if isSessionInterrupted { return true }
            if await driver.hasFrames() {
                framesSince = nil
                return true
            }
            if ContinuousClock.now >= end {
                isSessionDown = true
                note(.noFrames, [])
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
        return false
    }

    /// The camera did not start, or it died with nothing being written: again
    /// by itself. After the quick tries there is the page with «Riprova», and
    /// the others go on behind it.
    private func lose() {
        guard isScreenOpen else { return }
        // A lens without a rate will not have one in a second.
        if frameRate(book.current) == nil { retry.skipQuick() }
        let pause = retry.next(at: environment.now()) { [weak self] in await self?.tryAgain() }
        journal?.add("again in \(pause)")
        if !retry.isSlow {
            apply(.lost)
        } else if !state.isUnavailable {
            apply(.lost)
            apply(.failed(.cameraFailed))
            journal?.hush()
        }
        followAudio()
    }

    private func tryAgain() async {
        await inOrder {
            guard self.canTurnOn else { return }
            guard self.environment.isInFront() else {
                self.isPutOff = true
                self.journal?.add("not in front: it waits")
                return
            }
            await self.turnOn(fromScratch: true)
        }
    }

    /// The screen went away: a running recording is closed and kept. Returns
    /// when it has been handed over too.
    public func close() async {
        isScreenOpen = false
        journal?.speak()
        journal?.add("close")
        retry.cancel()
        soundBack?.cancel()
        isPutOff = false
        await inOrder {
            await self.perform(.closedScreen)
            self.apply(.closedScreen)
            // The app may be stopped half-way: the drive would look slow.
            await self.storage.stopTesting()
            self.followValues()
            self.endComparisons()
            await self.driver.stop()
            self.followAudio()
            self.isSessionInterrupted = false
            self.activeStabilization = nil
        }
        await handover?.value
        // iOS lets the app work until this returns: a drive that writes gets
        // some of that time, one that hangs not all of it.
        if await late?.get(within: SecondFile.patience) == true { await handover?.value }
    }

    /// Another session is about to use the camera (the QR scanner). Called
    /// after `close`: from here to `takeBack`, or to the next `open`, nothing
    /// touches it. What is chosen meanwhile is put in use by `open`.
    public func lend() async {
        isLent = true
        journal?.add("lent to the scanner")
        await storage.stopTesting()
        await lastChange?.value
        // What was already on its way to the camera comes before this.
        await driver.stop()
    }

    public func takeBack() { isLent = false }

    private func inOrder(_ work: @escaping @MainActor () async -> Void) async {
        let previous = life
        let mine = Task {
            await previous?.value
            await work()
        }
        life = mine
        await mine.value
    }

    /// - Returns: whether it runs, or will when iOS gives the camera back.
    private func startSession() async -> Bool {
        guard !isLent, isScreenOpen else { return false }
        isSessionDown = false
        framesSince = environment.now()
        do {
            try await driver.start()
        } catch {
            isSessionDown = true
            note(.notRunning, error is CaptureError ? [] : ErrorCause.chain(error))
        }
        // It may have died meanwhile (`take`).
        return !isSessionDown
    }

    private func note(_ stage: CameraFailure.Stage, _ causes: [ErrorCause]) {
        let settings = book.current
        var found = CameraFailure(
            date: environment.now(), stage: stage, causes: causes, isInFront: environment.isInFront())
        found.lens = lensID
        found.format = settings.fileFormat
        found.size = "\(settings.resolution.width)x\(settings.resolution.height)"
        found.fps = frameRate(settings)?.fps ?? settings.wantedFPS
        found.wantsMicrophone = hasMicrophone
        // What iOS said is not replaced by words of ours.
        if stage != .microphone, found.isFromIOS || failure?.isFromIOS != true { failure = found }
        journal?.add("failed, \(stage.rawValue): \(found.causes.map(\.short).joined(separator: " / "))")
        // One that goes on failing must not push the others out of the file.
        guard !found.isSame(as: noted) else { return }
        noted = found
        let previous = noting
        noting = Task { [found, driver, failures] in
            await previous?.value
            var whole = found
            whole.audioRoute = await driver.audioRoute()
            await Blocking.run { [whole] in failures.add(whole) }
        }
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

    /// While recording: only the lenses that have this rate, in the colours
    /// being recorded.
    public func canSelect(lens id: String) -> Bool {
        guard state.isRunning, let active else { return capabilities.lens(id) != nil }
        return capabilities.canSwitch(to: id, whileRecordingAt: active.fps, resolution: active.resolution)
            && refusal(forLens: id) == nil
    }

    /// Why a lens that has this rate cannot be used now; `nil` = it can.
    public func refusal(forLens id: String) -> ChangeRefusal? {
        guard state.isRunning, let active, filmed != .rec709,
            capabilities.lens(id)?.has(filmed, fps: active.fps, at: active.resolution) != true
        else { return nil }
        return .lensWithout(filmed, fps: active.fps)
    }

    /// - Returns: whether the lens is in use now.
    @discardableResult
    public func select(lens id: String) async -> Bool {
        refusal = refusal(forLens: id)
        guard canSelect(lens: id) else { return false }
        let before = lensID
        lensID = id
        guard await reconfigure() else {
            lensID = before
            await goBack()
            refusal = .cameraFailed
            return false
        }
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
        next = next.finite
        refusal = refusal(for: next.current)
        guard refusal == nil else { return false }
        book = next
        if next.current != before.current, state != .off, !state.isUnavailable {
            guard await reconfigure() else {
                book = before
                await goBack()
                refusal = .cameraFailed
                return false
            }
        }
        remember()
        return true
    }

    /// The camera refused a change: the values of before. When it does not take
    /// those either, it is dead.
    private func goBack() async {
        if await !reconfigure(), state == .ready { lose() }
    }

    /// Whether these settings can be put in use now; `nil` = yes. To say it
    /// before the tap.
    public func refusal(for settings: CameraSettings) -> ChangeRefusal? {
        guard state.isWriting else { return nil }
        let fixed: Set<SettingDifference.Setting> = [
            .resolution, .frameRate, .shape, .stabilization, .saveFormat, .custom,
        ]
        var changed = settings.differences(from: book.current, lutName: { _ in "" }).map(\.setting)
            .filter(fixed.contains)
        // Other words for the same file.
        if settings.fileFormat == book.current.fileFormat { changed.removeAll { [.saveFormat, .custom].contains($0) } }
        return changed.isEmpty ? nil : .whileRecording(changed)
    }

    /// A tap on a preset: in use at once.
    /// - Returns: whether it is (if not, `refusal` says why), and the way back
    ///   when changes that were not saved were left (`undoPreset`).
    @discardableResult
    public func selectPreset(_ id: UUID) async throws(PresetError) -> (isApplied: Bool, undo: PresetBook.Undo?) {
        guard book.presets.contains(where: { $0.id == id }) else { throw .notFound }
        var undo: PresetBook.Undo?
        let isApplied = (try? await use { undo = try $0.select(id) }) ?? false
        return (isApplied, isApplied ? undo : nil)
    }

    /// «Ripristina»: every value at once, or none (`PresetBook.restore`).
    /// - Returns: as `selectPreset`; `undo` is `nil` when nothing changed.
    @discardableResult
    public func restore(_ origin: PresetBook.Origin) async throws(PresetError) -> (isApplied: Bool, undo: PresetBook.Undo?) {
        guard book.settings(of: origin) != nil else { throw .notFound }
        var undo: PresetBook.Undo?
        let isApplied = (try? await use { undo = try $0.restore(origin) }) ?? false
        return (isApplied, isApplied ? undo : nil)
    }

    /// «Annulla» after `selectPreset` and `restore`.
    @discardableResult
    public func undoPreset(_ undo: PresetBook.Undo) async -> Bool {
        await use { $0.undo(undo) }
    }

    /// After any change of the library, and when a file could not be read.
    func readLUTs() {
        let now = environment.library?.all ?? LUTItem.builtIn
        if now != luts { luts = now }
    }

    /// What happens now: the choice (`galleryCopy`), or yes when it must be.
    public var copiesToGallery: Bool {
        let plan = nextPlan
        return plan.main?.galleryCopy == true || plan.second?.place == .phone
    }

    /// Of the next take: the one that runs has its files.
    public func setTarget(_ target: SaveTarget) {
        storage.target = target
        remember()
        checkSpace()
    }

    public func setZoom(_ factor: Double) async {
        guard factor.isFinite, !isLent else { return }
        zoom = await driver.setZoom(factor)
    }

    /// A tap (`locked` false) or a long press. What is fixed in the PRO panel
    /// stays: with the focus fixed only the exposure moves to the point.
    public func focus(at point: SIMD2<Double>?, locked: Bool) async {
        if isLent { return }
        if let point, !point.x.isFinite || !point.y.isFinite { return }
        isFocusLocked = locked
        await driver.focus(at: point, locked: locked)
    }

    // MARK: - Recording

    /// Refused while iOS holds the camera, without space or too hot: the
    /// screen says which.
    /// - Parameter rotation: how the phone is held now; it stays to the end.
    public func record(rotation: Int) async {
        guard canRecord else { return }
        // A format just chosen is still on its way to the camera: under a
        // file already open it would change the size of the frames.
        var seen: Task<Void, Never>?
        while let change = lastChange, change != seen {
            await change.value
            seen = change
        }
        // It could not take what is chosen after the last take: not in silence.
        if given == nil, !isSessionDown { await goBack() }
        guard canRecord else { return }
        fileRotation = rotation
        checkSpace()
        guard space != .stop, !isTooHotForRate else { return }
        let isResuming = state.isInterrupted
        apply(.record)
        endAdjusting()
        wasRecordingCut = false
        lastClosed = nil
        startFailed = false
        let start = Task { await self.startFile(rotation: rotation, restart: isResuming) }
        starting = start
        let isWriting = await start.value
        // Otherwise it was ended meanwhile: `closeFiles` does the rest.
        guard state == .opening else { return }
        if isWriting { recordingSince = environment.now() }
        apply(isWriting ? .started : .startFailed)
        if !isWriting, isSessionDown { lose() }
        await takeWaitingColours()
    }

    /// A take is over: the camera takes the colours kept away from it
    /// (`reconfigureNow`).
    private func takeWaitingColours() async {
        guard given == nil, !state.isWriting, state != .off, !state.isUnavailable, !isSessionDown else { return }
        await goBack()
    }

    private var canRecord: Bool { (state == .ready || state.isInterrupted) && !isSessionInterrupted }

    private func startFile(rotation: Int, restart: Bool) async -> Bool {
        // No effect on a session that runs.
        if isSessionDown || restart {
            let isBack = isSessionDown ? await bringUp(fromScratch: true) : await startSession()
            guard isBack else {
                startFailed = true
                return false
            }
        }
        let take = await storage.take(
            book.current.fileFormat, conditions, settings: book.current, rates: rates, rotation: rotation,
            store: store, date: environment.now)
        running = take
        do {
            try await driver.startRecording(rotation: rotation, take: take)
            storage.began()
            return true
        } catch {
            // Written down before the file was opened: without this it would
            // come back at the next launch as a video to recover.
            for id in take.unsettledOnPhone() { store.discardEmpty(id) }
            storage.didNotBegin(take)
            running = nil
            startFailed = true
            return false
        }
    }

    public func stop() async {
        await perform(.stop)
        await handover?.value
    }

    /// «Chiudi» on the card of an interruption.
    public func dismissInterruption() {
        guard state.isInterrupted else { return }
        wasRecordingCut = false
        if isSessionDown {
            Task { await self.startOver() }
        } else {
            apply(.opened)
            bringSoundBack()
        }
    }

    /// Every second or so while the screen is open.
    public func tick() async {
        storage.refresh()
        // Not on the way of a tick: a drive takes its time, and the speed test
        // writes for seconds.
        Task {
            if self.state == .ready { await self.storage.checkIfNeeded() }
            if self.state == .ready { await self.storage.measureIfNeeded(for: self.nextPlan) }
        }
        checkSpace()
        if space == .stop, state == .recording { await perform(.interrupted(.noSpace)) }
        await checkFrames()
        await readStabilization()
    }

    /// Not while a take is being opened or closed.
    private func checkFrames() async {
        guard let since = framesSince, state == .ready || state == .recording, !isSessionInterrupted,
            environment.now().timeIntervalSince(since) >= frameSeconds
        else { return }
        let areThere = await driver.hasFrames()
        guard framesSince == since else { return }
        framesSince = nil
        if !areThere { await died(.noFrames, []) }
    }

    /// `take`, until what it closed has been handed over (tests).
    func handle(_ event: CaptureEvent) async {
        await take(event)
        await handover?.value
    }

    /// Never waits for the gallery copy: the next event may be the one that
    /// must end the next recording.
    func take(_ event: CaptureEvent) async {
        switch event {
        case .interrupted(let cause):
            isSessionInterrupted = true
            if state == .ready {
                wasRecordingCut = false
                // Not about this interruption: no recording was running.
                lastClosed = nil
            }
            isHeldForSound = cause == .phoneCall
            await perform(.interrupted(cause))
            filmWithoutSound()
        // The camera works again. After a recording that was cut the screen
        // keeps saying so: «Riprendi» is the operator's.
        case .interruptionEnded:
            isSessionInterrupted = false
            if framesSince != nil { framesSince = environment.now() }
            if state.isInterrupted, !wasRecordingCut { apply(.opened) }
        case .pressure(let level):
            if level != heat { journal?.add("heat: \(level.rawValue)") }
            heat = level
            if isTooHotForRate, state.isRunning { await perform(.interrupted(.heat)) }
        // Late, when the operator has already stopped: the close says how it went.
        case .recordingFailed:
            if state.isRunning { await perform(.interrupted(.failure)) }
        case .sessionFailed(let causes, let isMicrophone):
            await died(state == .off && isScreenOpen ? .start : .runtime, causes, isMicrophone: isMicrophone)
        }
    }

    private func died(_ stage: CameraFailure.Stage, _ causes: [ErrorCause], isMicrophone: Bool = false) async {
        note(stage, causes)
        isSessionDown = true
        // The next try is without it; back at the next `open`, or before when
        // somebody else had it.
        let isTaken = hasMicrophone && causes.contains(where: \.isSoundTaken)
        if isMicrophone || isTaken { hasMicrophone = false }
        if isTaken { isMicrophoneTaken = environment.isInCall() || soundTries < soundPauses.count }
        // Who is turning it on sees it; a cut recording stays on the screen,
        // and «Riprendi» starts the session again.
        if state == .off || state.isUnavailable || state.isInterrupted && wasRecordingCut { return }
        guard state.isWriting else { return lose() }
        await perform(isTaken ? .interrupted(.phoneCall) : .failed(.cameraFailed))
    }

    // MARK: - The sound during a phone call

    /// A phone call was answered, or is over.
    public func callsChanged() {
        if environment.isInCall() {
            filmWithoutSound()
        } else {
            soundTries = 0
            bringSoundBack()
        }
    }

    /// With the microphone in it, iOS keeps the whole session still until the
    /// end of the call: one made again without it films at once. Not while the
    /// phone only rings: the session comes back by itself.
    private func filmWithoutSound() {
        guard hasMicrophone, isHeldForSound, environment.isInCall() else { return }
        journal?.add("in a call: without the microphone")
        hasMicrophone = false
        isMicrophoneTaken = true
        isSessionInterrupted = false
        isSessionDown = true
        // As in `died`.
        if state == .off || state.isUnavailable || state.isWriting || state.isInterrupted && wasRecordingCut { return }
        lose()
    }

    private func bringSoundBack() {
        soundBack?.cancel()
        guard isMicrophoneTaken, isScreenOpen, !environment.isInCall(), soundTries < soundPauses.count else { return }
        let pause = soundPauses[soundTries]
        soundBack = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            await self?.takeSoundBack()
        }
    }

    /// Never in a take: its file has no place for the sound. It is asked again
    /// when the take is over, and when the camera is on again.
    private func takeSoundBack() async {
        await inOrder {
            let isReady = self.state == .ready && !self.isSessionDown && !self.isSessionInterrupted
            // Down behind the card of a cut take: «Riprendi» starts it with the sound.
            guard self.isMicrophoneTaken, self.isScreenOpen, !self.isLent, !self.environment.isInCall(),
                isReady || self.state.isInterrupted && self.isSessionDown
            else { return }
            self.soundTries += 1
            self.isMicrophoneTaken = false
            self.hasMicrophone = true
            self.journal?.add("the microphone again")
            if isReady { await self.goBack() }
        }
    }

    /// An event that may end a recording. Returns when no file is being
    /// closed any more, whoever asked for it.
    private func perform(_ event: RecordingEvent) async {
        if apply(event) == .closeFile, case .closing(let cause) = state {
            wasRecordingCut = cause != nil
            closing = Task { await self.closeFiles(cause: cause) }
        }
        await closing?.value
    }

    private func closeFiles(cause: InterruptionCause?) async {
        // Closed while it was still being opened: first it opens, or the file
        // would go on by itself with nobody to stop it. A drive that does not
        // open is not waited for.
        starting?.cancel()
        _ = await starting?.value
        starting = nil
        var closed = ClosedRecording(seconds: 0, files: 0, cause: cause)
        var saved: [UUID] = []
        let ended = await driver.stopRecording()
        await settle(ended, of: running, active, &closed, &saved)
        // It is there, and is said to be still open (`storage`).
        if let late = ended.late, running?.plan.main == nil {
            closed.seconds = late.seconds
            closed.files = 1
        }
        if let running {
            storage.ended(running, ended)
            if let late = ended.late { follow(late, of: running) }
        }
        running = nil
        if closed.files == 0, closed.problem == nil { closed.problem = .empty }
        lastClosed = closed
        recordingSince = nil
        apply(.fileClosed)
        // The operator stopped it, and something else happened while it was
        // being closed: nothing was cut.
        if !wasRecordingCut {
            if state.isInterrupted, !isSessionInterrupted { apply(.opened) }
            if isSessionDown { lose() }
        }
        checkSpace()
        remember()
        handOver(saved)
        await takeWaitingColours()
        bringSoundBack()
    }

    /// Writes down how the files ended, as far as they have.
    private func settle(
        _ ended: TakeRecorder.Outcome, of take: Take?, _ active: ActiveCapture?, _ closed: inout ClosedRecording,
        _ saved: inout [UUID]
    ) async {
        let isAlone = take?.plan.main == nil
        for outcome in ended.phone {
            guard let id = UUID(uuidString: outcome.url.deletingPathExtension().lastPathComponent),
                store.unsettled.contains(id)
            else { continue }
            switch outcome.result {
            case .success(let file):
                try? store.finish(id)
                let format = store.recording(id)?.kind.format ?? .standard
                // The same seconds twice, when there is another file too.
                if format == .standard || isAlone {
                    closed.seconds += file.seconds
                    closed.files += 1
                }
                saved.append(id)
                measure(file, format, active, of: take, endedBy: closed.cause)
            case .failure(MovieWriterError.empty):
                store.discardEmpty(id)
            case .failure:
                await judge(id, &closed, &saved)
            }
        }
        // Begun, but with no writer (a second file that could not be opened).
        for id in take?.unsettledOnPhone(isSecondClosed: ended.late == nil) ?? [] { await judge(id, &closed, &saved) }
        for case .success(let file) in ended.drive.map(\.result) {
            measure(file, take?.plan.second?.format ?? .standard, active, of: take, endedBy: closed.cause)
            guard isAlone else { continue }
            closed.seconds += file.seconds
            closed.files += 1
        }
        // Cut with its drive: what is safe there.
        if closed.files == 0, let stop = ended.stopped, stop.seconds > 0 {
            closed.seconds = stop.seconds
            closed.files = 1
        }
    }

    /// Until then nobody judges, copies or frees that file.
    private func follow(_ late: TakeRecorder.Late, of take: Take) {
        // The camera may be set for something else by then.
        let active = active
        let earlier = self.late
        let isClosed = Later<Bool>()
        self.late = isClosed
        Task {
            let ended = await late.end.value
            var closed = ClosedRecording(seconds: 0, files: 0)
            var saved: [UUID] = []
            await settle(ended, of: take, active, &closed, &saved)
            storage.closed(take, ended)
            handOver(saved)
            _ = await earlier?.get()
            isClosed.set(true)
        }
    }

    private func handOver(_ saved: [UUID]) {
        let items = saved.compactMap(store.recording)
        guard !items.isEmpty else { return }
        let recorded = environment.recorded
        let earlier = handover
        handover = Task {
            await recorded(items)
            // Whoever waits for the last one waits for them all.
            await earlier?.value
        }
    }

    /// - Parameter cause: what ended the take, if not the operator.
    private func measure(
        _ file: RecordedFile, _ format: FileFormat, _ active: ActiveCapture?, of take: Take?,
        endedBy cause: InterruptionCause?
    ) {
        guard cause != .failure, let active, let rate = MeasuredRate.bytesPerMinute(file, fps: active.fps) else { return }
        let crop = take.flatMap { Self.crop(active, $0.shape, rotation: $0.rotation) }
        memory.measured[Self.rateKey(active, crop, format)] = rate
    }

    /// What is on disk may still play: treated as after a crash.
    private func judge(_ id: UUID, _ closed: inout ClosedRecording, _ saved: inout [UUID]) async {
        guard let found = await store.recoverFailed(id, playableSeconds: playableSeconds) else { return }
        if found.state == .finished {
            closed.seconds += found.seconds
            closed.files += 1
            saved.append(id)
        } else {
            closed.problem = .damaged
        }
    }

    @discardableResult
    private func apply(_ event: RecordingEvent) -> RecordingEffect {
        let step = state.applying(event)
        state = step.state
        return step.effect
    }

    // MARK: -

    /// The files of the next take, and what to say before it.
    public var nextPlan: TakePlan {
        storage.plan(book.current.fileFormat, conditions)
    }

    /// For `SaveRules`.
    public var conditions: SaveConditions {
        let lens = capabilities.lens(lensID)
        let colours = VideoColour.allCases.filter { colour in
            // The files that are being opened get the frames of now.
            if state == .opening, colour != .rec709, colour != filmed { return false }
            return active.map { lens?.has(colour, fps: $0.fps, at: $0.resolution) == true } ?? (colour == .rec709)
        }
        return SaveConditions(
            regia: environment.regia(), colours: Set(colours),
            codecs: active?.lacksH264 == true ? capabilities.codecs.subtracting([.h264]) : capabilities.codecs,
            hasDrives: storage.isSupported, resolution: active?.resolution ?? book.current.resolution,
            fps: active?.fps ?? book.current.wantedFPS, phone: phone)
    }

    /// What a minute of each format weighs at the size and the rate in use.
    public var rates: FormatRates {
        var measured: [FileFormat: Int64] = [:]
        var share = 1.0
        if let active {
            let crop = Self.crop(active, book.current.shape, rotation: fileRotation)
            if let crop { share = Double(crop.width) / Double(active.resolution.width) }
            let start = Self.rateKey(active, crop)
            for (key, rate) in memory.measured {
                if key == start {
                    measured[.standard] = rate
                } else if key.hasPrefix(start + "-"), let format = FileFormat(id: String(key.dropFirst(start.count + 1))) {
                    measured[format] = rate
                }
            }
        }
        return FormatRates(
            nominal: active.map(Self.estimate) ?? 1, measured: measured, resolution: active?.resolution ?? .uhd4K,
            fps: active?.fps ?? 30, share: share)
    }

    private static func crop(_ active: ActiveCapture, _ shape: VideoShape, rotation: Int) -> FrameCrop? {
        shape.crop(width: active.resolution.width, height: active.resolution.height, rotation: rotation)
    }

    /// What the file keeps of the frame, 0...1 of the sensor's: the only part
    /// to show.
    public var visiblePart: CGRect { book.current.shape.part(rotation: fileRotation) }

    /// The phone turned, or the screen: how the next file will be, as `record`
    /// will be told. The one being written stays.
    public func setFileRotation(_ degrees: Int) {
        guard !state.isWriting, degrees != fileRotation else { return }
        fileRotation = degrees
        checkSpace()
    }

    private var lutLimit: Int? { Self.isRendered(book.current) ? lutFrameRateLimit : nil }

    /// A pass of the GPU on every frame: a LUT, or the conversion of a Log or
    /// an HDR.
    private static func isRendered(_ settings: CameraSettings) -> Bool {
        settings.lutID != nil || settings.fileFormat.isOriginal
    }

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

    /// `nil` = the lens has none at this size.
    private func frameRate(_ settings: CameraSettings) -> ResolvedFrameRate? {
        capabilities.resolve(
            wanted: settings.wantedFPS, lens: lensID, resolution: settings.resolution,
            lutLimit: Self.isRendered(settings) ? lutFrameRateLimit : nil)
    }

    private func reconfigureNow() async -> Bool {
        guard !isLent else { return true }
        let settings = book.current
        // First: whatever is decided below is about the state of after.
        let table: CubeLUT? = if let id = settings.lutID { await environment.loadedTable(id) } else { nil }
        let recording = state.isRunning ? active : nil
        guard let rate = frameRate(settings) else {
            note(.configure, ErrorCause.chain(CaptureError.noFrameRate))
            return false
        }
        // The rate of a recording never moves, whatever the lens allows.
        let fps = recording?.fps ?? rate.fps
        do {
            // A lens or a rate without these colours: `nextPlan` says so, and
            // records Standard.
            var used = settings
            let hasColour =
                capabilities.lens(lensID)?.has(settings.fileFormat.colour, fps: fps, at: settings.resolution) ?? false
            // Nor does a take change colours half way: they come after it.
            let waits = recording != nil && hasColour && settings.fileFormat.colour != filmed
            if !hasColour || waits { used.saveFormat = .standard }
            let file = used.fileFormat
            try driver.setLUT(table, intensity: settings.lutIntensity, inVideo: settings.lutInVideo)
            let wanted = Configured(
                lensID: lensID, resolution: settings.resolution, fps: fps, stabilization: settings.stabilization,
                microphone: hasMicrophone, colour: file.colour, isProRes: file.isOriginal && file.isProRes)
            var isDone = false
            if configured == wanted { isDone = await driver.apply(used) }
            if !isDone {
                let isSameLens = configured?.lensID == wanted.lensID
                let began = ContinuousClock.now
                (configured, given) = (nil, nil)
                // The picture of before was that of the camera of before.
                endAdjusting()
                active = try await driver.configure(
                    lens: wanted.lensID, settings: used, fps: fps, audio: hasMicrophone)
                journal?.add(
                    "configured: \(wanted.lensID) \(settings.resolution.rawValue) \(fps) \(file.id), "
                        + "microphone \(active?.hasAudio == true)", began.elapsed)
                if let causes = active?.microphoneCauses, !causes.isEmpty {
                    note(.microphone, causes)
                    hasMicrophone = false
                }
                configured = wanted
                configured?.microphone = hasMicrophone
                filmed = wanted.colour
                // The camera starts again from its own zoom and from
                // automatic: the screen must not say otherwise.
                isFocusLocked = false
                zoom = isSameLens && zoom != 1 ? await driver.setZoom(zoom) : 1
            }
            given = waits ? nil : (settings: settings, lensID: wanted.lensID)
        } catch {
            note(.configure, ErrorCause.chain(error))
            return false
        }
        isLUTMissing = settings.lutID != nil && table == nil
        // The library knows now that a file is damaged, or whole again.
        readLUTs()
        if isComparingLUT, table == nil { compareLUT(false) }
        // The rate decides about the aids.
        showPreview()
        frameRateLimit = recording == nil ? rate.limit : frameRateLimit
        await readStabilization()
        checkSpace()
        return true
    }

    /// iOS decides, and may change its mind: asked after every change and
    /// every `tick`. Known only while the session runs.
    private func readStabilization() async {
        guard state != .off, !state.isUnavailable else { return }
        let mode = await driver.activeStabilization()
        activeStabilization = state == .off || state.isUnavailable ? nil : mode
    }

    private func checkSpace() {
        guard let free = environment.freeBytes() else { return }
        if let total = environment.totalBytes() {
            let now = PhoneStorage(totalBytes: total, freeBytes: free)
            if now != phone { phone = now }
        }
        // What this recording has written still needs its other copies.
        let recorded = recordingSince.map { max(0, environment.now().timeIntervalSince($0)) / 60 } ?? 0
        let left = storage.minutesLeft(
            running?.plan ?? nextPlan, freeBytes: free, rates: rates, recordedMinutes: recorded,
            stopped: running == nil ? nil : storage.secondStop)
        space = SpaceBudget.level(minutes: left)
        let minutes = active == nil || left.isInfinite ? nil : Int(left)
        if minutes != minutesLeft { minutesLeft = minutes }
    }

    /// A picture that is cut has rates of its own.
    static func rateKey(_ active: ActiveCapture, _ crop: FrameCrop? = nil, _ format: FileFormat = .standard) -> String {
        "\(active.resolution.rawValue)-\(active.fps)" + (crop.map { "~\($0.width)x\($0.height)" } ?? "")
            + (format == .standard ? "" : "-\(format.id)")
    }

    /// Until a recording has been measured: 200 MB a minute for 4K 30, in
    /// proportion to the pixels per second.
    static func estimate(_ active: ActiveCapture) -> Int64 {
        let pixels = Double(active.resolution.width * active.resolution.height * active.fps)
        return Int64(200_000_000 * pixels / Double(3840 * 2160 * 30))
    }

    func remember() {
        memory.book = book
        memory.lensID = lensID
        memory.galleryCopy = galleryCopy
        memory.target = storage.target
        memory.aids = aids
        // `use` lets no NaN in; should one come, only its value is lost.
        let encoder = JSONEncoder()
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            // not translated: values of the file
            positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        if let data = try? encoder.encode(memory) { environment.save(data) }
    }
}

extension RecordingState {
    /// From the tap to the stop.
    var isRunning: Bool { self == .opening || self == .recording }
    /// The size and the rate of the frames must stay.
    var isWriting: Bool { isRunning || isClosing }
    var isClosing: Bool { if case .closing = self { true } else { false } }
    var isInterrupted: Bool { if case .interrupted = self { true } else { false } }
    var isUnavailable: Bool { if case .unavailable = self { true } else { false } }
}
