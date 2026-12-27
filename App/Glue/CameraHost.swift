import CutmanAppModel
import CutmanCamera
import Foundation
import Observation
import UIKit

/// The camera inside the app (T16.18): opens and closes it with the screen,
/// joins `CameraController` to the queue, the gallery, the heat pause and
/// iOS. What to draw is in `CameraScreen`; every rule of the recording is in
/// CutmanCamera.
@MainActor
@Observable
final class CameraHost {
    enum Access: Equatable {
        /// Something was never asked: the explanation first (O14a).
        case explain
        /// Without the camera there is nothing to do here (O14b).
        case refused
        case ready
    }

    enum Failure: Equatable {
        /// The folder of the recordings could not be made.
        case noFolder
        case noEngine
    }

    /// Over the picture, one at a time.
    enum Panel: Equatable {
        case format, lut, pro, presets, aids
    }

    /// In front of the whole camera. Never while recording.
    enum Card {
        /// The file is being read: a big one takes a while.
        case reading(ReadingFile)
        case importing(LUTImport)
        case newPreset
        case creating(LUTDraft)
        /// Why the file is not one to import.
        case refused(String)

        /// It shows the live picture in a place of its own. «Crea LUT» on a
        /// phone held upright leaves it where it is.
        func movesPicture(isLandscape: Bool) -> Bool {
            switch self {
            case .importing: true
            case .creating: isLandscape
            case .reading, .newPreset, .refused: false
            }
        }

        /// The camera is seen above it, and its notices with the labels of the
        /// picture are the card's.
        func hasNotices(isLandscape: Bool) -> Bool {
            if case .creating = self { !isLandscape } else { false }
        }
    }

    /// Where the focus was set, on the sensor.
    struct FocusMark: Equatable {
        var point: SIMD2<Double>
        /// The focus is fixed in the PRO panel: the tap moves the light only.
        var isLightOnly = false
        var id = UUID()
    }

    let model: AppModel
    private(set) var controller: CameraController?
    private(set) var failure: Failure?
    private(set) var access: Access
    private(set) var isAsking = false
    private(set) var mayHear = false
    /// Not even with the permission, when iOS did not give the microphone.
    var hasMicrophone: Bool { mayHear && controller?.active?.hasAudio != false }
    /// Why there is no camera at all (`noEngine`).
    private var engineFailure: CameraFailure?
    /// Why the camera is not on.
    var cameraFailure: CameraFailure? { engineFailure ?? controller?.failure }
    private(set) var hasPhotos = false
    private(set) var place = ScreenPlace()
    private(set) var battery: BatteryReading?
    private(set) var freeBytes: Int64?
    /// What the last action did; it goes away by itself.
    var message: CameraNotice?
    private(set) var batteryNotice: CameraNotice?
    /// «Annulla», for the seconds it is offered (`CameraHost+Presets`).
    private(set) var undoNotice: CameraNotice?
    /// A recording something else ended: its card stays until the operator
    /// answers, also after the app was away.
    private(set) var cut: ClosedRecording?
    /// The label of the evening, kept while the regia does not answer.
    private(set) var label: String?
    private(set) var focusMark: FocusMark?
    private(set) var isStarting = false
    /// Delivered recordings whose movie stays on the phone only because the
    /// gallery copy the operator asked for is missing.
    private(set) var waitingForCopy: [UUID] = []
    /// Recorded without the regia and not in the gallery yet.
    private(set) var onlyInApp = 0
    var panel: Panel? { didSet { if panel != oldValue { followPanel(from: oldValue) } } }
    var isFormatOpen: Bool {
        get { panel == .format }
        set { panel = newValue ? .format : nil }
    }
    /// The one open in the PRO panel.
    var control = ManualControl.iso
    /// The first touch and the letting go of a slider, in order.
    @ObservationIgnored var touching: Task<Void, Never>?
    /// The seconds the picture stays split after a tap on a value.
    @ObservationIgnored var holding: Task<Void, Never>?
    /// See `CameraHost+LUT.swift`.
    var card: Card?
    /// The buttons of the phone that record (`CameraHost+Buttons`).
    var buttons: RecordButtons { didSet { buttons.keep(in: parts.memory) } }
    @ObservationIgnored var presses = ButtonPresses()
    /// The page of «Impostazioni» that is open.
    var settingsPage: SettingsPage? {
        didSet { if settingsPage != oldValue { settingsSlide = .between(oldValue, settingsPage) } }
    }
    /// The way it came.
    private(set) var settingsSlide = PageSlide.forward
    /// The name of a LUT to ask about at once (fixtures).
    @ObservationIgnored var firstDelete: String?
    /// The file picker of iOS, over the camera.
    var isPickingLUT = false
    /// Only the picture on the screen (`CameraHost+Clean`). Never kept for
    /// the next launch.
    var isClean = false
    /// «Video sul supporto»; `nil` until there is a camera to ask for the drives.
    private(set) var driveVideos: DriveVideosDesk?
    /// How the phone is held, in degrees as for `rotation`; `nil` = not known,
    /// or not asked yet (`CameraHost+Shape`).
    var held: Int?
    @ObservationIgnored var holdFollower: Task<Void, Never>?
    /// What was already wrong when the controls went away.
    @ObservationIgnored var knownTroubles: Set<Trouble> = []
    @ObservationIgnored let parts: CameraParts
    /// The last `.cube` given to share.
    @ObservationIgnored var lastExport: URL?
    /// Who is showing the values of the sensor now.
    @ObservationIgnored var valueViewers: Set<String> = []
    @ObservationIgnored private var slides: [(slider: String, edit: (inout CameraSettings) -> Void)] = []
    @ObservationIgnored private(set) var sliding: Task<Void, Never>?
    @ObservationIgnored private let space: FreeSpace
    @ObservationIgnored private(set) var driver: (any CaptureDriving)?
    @ObservationIgnored private var sceneIsOn = false
    private var sceneIsActive = false
    private var scannerIsShown = false
    private var movieIsShown = false
    private var wanted = false
    private(set) var isOpen = false
    /// Opening and closing, one at a time, in the order they were asked.
    @ObservationIgnored private var life: Task<Void, Never>?
    @ObservationIgnored private var remaking: Task<Void, Never>?
    @ObservationIgnored private var copying: Task<Void, Never>?
    @ObservationIgnored private var pulse: Task<Void, Never>?
    @ObservationIgnored var hideMessage: Task<Void, Never>?
    @ObservationIgnored private var hideBattery: Task<Void, Never>?
    @ObservationIgnored private var hideUndo: Task<Void, Never>?
    @ObservationIgnored private(set) var pendingUndo: PresetBook.Undo?
    /// Nobody asked for them: said one after the other, when «Annulla» leaves
    /// the place.
    @ObservationIgnored var waitingNotices: [CameraNotice] = []
    /// One of them, on the screen for less than its seconds.
    @ObservationIgnored var unread: CameraNotice?
    /// The LUT it was said about, and what was said.
    @ObservationIgnored private var seenMissingLUT: String?
    @ObservationIgnored private var missingLUTNotice: CameraNotice?
    @ObservationIgnored private var hideFocus: Task<Void, Never>?
    @ObservationIgnored private var zoomWanted: Double?
    @ObservationIgnored private var warnedBattery: Set<Int> = []
    @ObservationIgnored private var seenClosed: ClosedRecording?
    @ObservationIgnored var seenStorage = StorageSeen()
    @ObservationIgnored private var seenRate: String?
    @ObservationIgnored private var seenSteady = true
    @ObservationIgnored private var wasFocusLocked = false
    @ObservationIgnored private var saidNoPhotos = false
    /// What became of a video, said when the operator can see it. The failed
    /// copy says that the video is safe too: it takes the place of the other.
    @ObservationIgnored private var later: CameraNotice?
    /// `later` answers «Ferma»: it does not wait for its turn.
    @ObservationIgnored private var isLaterAnAnswer = false

    init(model: AppModel, parts: CameraParts, label: String? = nil) {
        self.model = model
        self.parts = parts
        self.label = label
        space = FreeSpace(read: parts.freeSpace)
        buttons = RecordButtons(keptIn: parts.memory)
        access = Self.access(parts.permissions)
        readPermissions()
        track()
    }

    // MARK: - What the screen reads

    var isRecording: Bool {
        guard let state = controller?.state else { return false }
        if case .closing = state { return true }
        return state == .recording
    }

    var isClosing: Bool {
        if case .closing = controller?.state { return true }
        return false
    }

    /// The camera works and nothing forbids a new recording.
    var canRecord: Bool {
        guard let controller, !isStarting, !controller.isSessionInterrupted, controller.space != .stop,
            !controller.isTooHotForRate
        else { return false }
        if case .interrupted = controller.state { return true }
        return controller.state == .ready
    }

    var rotation: Int { ScreenOrientation.rotation(place.orientation) }

    /// Why «Riprendi» does not work now; `nil` = it does.
    var resumeBlock: String? {
        guard let controller, !canRecord else { return nil }
        if controller.isUnavailable { return String(localized: "La fotocamera non si è accesa: tocca «Chiudi», poi «Riprova».") }
        if controller.isSessionInterrupted { return String(localized: "La fotocamera è ancora occupata: «Riprendi» si accende da solo.") }
        if controller.isTooHotForRate { return CameraWords.tooHot(fps: controller.active?.fps ?? 0) }
        if controller.space == .stop { return String(localized: "Libera spazio sul telefono per riprendere.") }
        return String(localized: "Riaccendo la fotocamera…")
    }

    // MARK: - Life

    /// The scene. Only the background closes the camera: Control Centre or a
    /// banner pulled down make it `inactive` and must not cut a recording.
    func scene(isActive: Bool, isBackground: Bool) {
        parts.journal?.add("scene \(isActive ? "active" : isBackground ? "background" : "inactive")")
        sceneIsActive = isActive
        if isActive { sceneIsOn = true }
        if isBackground { sceneIsOn = false }
        // Back from Settings: the answers may be others.
        if isActive, !isAsking { readPermissionsAgain() }
        changed()
        if isActive, let controller { Task { await controller.cameToFront() } }
    }

    func screen(_ place: ScreenPlace) {
        guard place != self.place else { return }
        self.place = place
        // The same turn as the picture: it decides where «left» is.
        controller?.setPreviewRotation(rotation)
        followShape()
    }

    /// The scanner has a camera session of its own: never both.
    func scanner(isShown: Bool) {
        scannerIsShown = isShown
        if !isShown {
            after { host in
                await QRScannerController.cameraIsFree()
                if !host.scannerIsShown { host.controller?.takeBack() }
            }
        }
        changed()
    }

    /// Before the scanner starts: the camera is closed, and nothing here
    /// touches it until the scanner has gone.
    func giveToScanner() async {
        changed()
        // In order with the rest: the scanner may have gone already.
        after { host in
            if host.scannerIsShown || host.model.isScannerOpen { await host.controller?.lend() }
        }
        await settled()
    }

    /// A video of a drive is being watched: the camera is closed meanwhile, its
    /// memory and the sound are for the player.
    func movie(isShown: Bool) async {
        movieIsShown = isShown
        changed()
        await settled()
    }

    /// Everything asked so far is done: the camera is open or closed, and the
    /// recordings closed are in the queue. The gallery copies may go on.
    func settled() async {
        await life?.value
    }

    /// The gallery copies asked so far are made, or have failed.
    func copied() async {
        await copying?.value
    }

    /// «Continua» (O14a): iOS asks, one at a time.
    func askPermissions() async {
        guard !isAsking else { return }
        isAsking = true
        for kind in CameraPermissions.Kind.allCases where parts.permissions.answer(kind) == .notAsked {
            await parts.permissions.ask(kind)
        }
        isAsking = false
        readPermissionsAgain()
        changed()
    }

    /// «Riprova» after the camera did not start.
    func reopen() {
        parts.journal?.add("«Riprova»")
        guard wanted else { return }
        after { host in
            if host.isOpen { await host.close() }
            if host.wanted { await host.open() }
        }
    }

    /// «Impostazioni › Camera» without the camera open: the choices need to
    /// know the lenses.
    func prepare() async {
        countWaitingForCopy()
        guard controller == nil else { return }
        guard let store = parts.store else {
            failure = .noFolder
            return
        }
        let make = parts.makeDriver
        let makeLibrary = parts.makeLibrary
        let driver: any CaptureDriving
        let library: LUTLibrary?
        do {
            (driver, library) = try await Task.detached { (try await make(), makeLibrary()) }.value
        } catch {
            let found = CameraFailure(
                date: parts.now(), stage: .engine, causes: ErrorCause.chain(error), isInFront: parts.isInFront())
            // Tried again every few seconds: once is enough.
            if engineFailure?.causes != found.causes {
                CameraFailureLog(folder: store.root).add(found)
                parts.journal?.add("failed, engine: \(found.code)")
            }
            engineFailure = found
            failure = .noEngine
            return
        }
        // Asked twice meanwhile (the camera and the settings): one is enough.
        guard controller == nil else { return }
        await space.refresh()
        guard controller == nil else { return }
        failure = nil
        engineFailure = nil
        self.driver = driver
        let controller = CameraController(driver: driver, store: store, environment: environment(library))
        controller.setPreviewRotation(rotation)
        followDrives(of: controller)
        parts.calls.changed = { [weak self] in
            guard let self else { return }
            parts.journal?.add("phone call: \(parts.calls.isInCall)")
            self.controller?.callsChanged()
        }
        self.controller = controller
        driveVideos = DriveVideosDesk(host: self, store: store, storage: controller.storage)
        freeBytes = space.bytes
        track()
    }

    nonisolated private static let memoryKey = "camera.memory"
    /// Saved choices this version cannot read, kept instead of overwritten.
    nonisolated private static let asideKey = "camera.memory.unreadable"

    private func environment(_ library: LUTLibrary?) -> CameraEnvironment {
        let memory = parts.memory
        let space = space
        var environment = CameraEnvironment(
            load: { memory.data(forKey: Self.memoryKey) }, save: { memory.set($0, forKey: Self.memoryKey) },
            freeBytes: { space.bytes }, lut: { BuiltInLUT(rawValue: $0)?.table },
            recorded: { [weak self] in await self?.handOver($0) },
            keepAside: { memory.set($0, forKey: Self.asideKey) }, now: parts.now, library: library,
            regia: { [model] in model.regiaUse }, drives: parts.drives, isInFront: parts.isInFront,
            journal: parts.journal, totalBytes: parts.totalSpace)
        environment.isInCall = { [calls = parts.calls] in calls.isInCall }
        return environment
    }

    private func readPermissions() {
        access = Self.access(parts.permissions)
        mayHear = parts.permissions.answer(.microphone) == .granted
        hasPhotos = parts.permissions.answer(.photos) == .granted
    }

    private func readPermissionsAgain() {
        let had = hasPhotos
        readPermissions()
        // The way out of «solo nell'app».
        if hasPhotos, !had { Task { await finishCopies() } }
    }

    private static func access(_ permissions: CameraPermissions) -> Access {
        if permissions.answer(.camera) == .denied { return .refused }
        return CameraPermissions.Kind.allCases.contains { permissions.answer($0) == .notAsked } ? .explain : .ready
    }

    private func after(_ work: @escaping @MainActor (CameraHost) async -> Void) {
        let previous = life
        life = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await work(self)
        }
    }

    private func updateLife() {
        let wants =
            sceneIsOn && !scannerIsShown && !model.isScannerOpen && !movieIsShown
            && !model.isEveningMode && access == .ready
        guard wants != wanted else { return }
        wanted = wants
        parts.journal?.add(
            "camera \(wants ? "wanted" : "not wanted"): scene \(sceneIsOn), scanner \(scannerIsShown || model.isScannerOpen), "
                + "movie \(movieIsShown), evening \(model.isEveningMode), permissions \(access)")
        if wants {
            after { host in
                if host.wanted, !host.isOpen { await host.open() }
            }
        } else {
            // The seconds iOS gives: asked now, given back when the file is
            // closed, in the queue and copied.
            let time = BackgroundTime()
            after { host in
                if !host.wanted, host.isOpen { await host.close() }
            }
            // Out of `life`: opening again never waits for a copy.
            Task {
                await settled()
                await copied()
                time.end()
            }
        }
    }

    private func open() async {
        await prepare()
        guard let controller, wanted else { return retryEngine() }
        await QRScannerController.cameraIsFree()
        isOpen = true
        await controller.open(camera: true, microphone: mayHear)
        showCard()
        startPulse()
        if !hasPhotos, controller.copiesToGallery, !saidNoPhotos {
            saidNoPhotos = true
            tell(CameraWords.noPhotos(isSent: model.sendsCameraVideos))
        }
        changed()
    }

    /// The same page as a camera that does not start, and the same rule: again
    /// by itself while it is on the screen.
    private func retryEngine() {
        guard wanted, failure == .noEngine else { return }
        remaking?.cancel()
        remaking = Task { [weak self, seconds = parts.engineSeconds] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            guard parts.isInFront() else { return retryEngine() }
            after { host in if host.wanted, !host.isOpen { await host.open() } }
        }
    }

    private func close() async {
        pulse?.cancel()
        pulse = nil
        panel = nil
        focusMark = nil
        await controller?.close()
        isOpen = false
        showControls()
        await syncHeat()
    }

    // MARK: - Recording

    func toggleRecording() async {
        if controller?.state == .recording {
            await controller?.stop()
        } else {
            await record()
        }
    }

    /// «Registra» and «Riprendi».
    func record() async {
        guard canRecord, let controller, let driver else { return }
        isStarting = true
        cut = nil
        withdrawUndo()
        clearMessage()
        keepDriveNews()
        tellWaiting()
        // The others stay: they work while recording too.
        if panel == .format { panel = nil }
        dismissCard()
        isPickingLUT = false
        // Before the first wait: from here nothing takes the screen away.
        model.isCameraRecording = true
        model.cameraStarts(at: parts.now())
        // Still on its way to the side of the shape: it gets there.
        let isTurning = shape.wantsLandscape.map { $0 != place.orientation.isLandscape } ?? false
        if !isTurning { ScreenOrientation.lock(to: place.orientation) }
        let turn = shape.rotation(held: await driver.captureRotation(), screen: rotation)
        // Of its two sides, the one of the file.
        if isTurning { ScreenOrientation.lock(to: ScreenOrientation.orientation(turn), isTurning: true) }
        await controller.record(rotation: turn)
        isStarting = false
        changed()
    }

    /// «Chiudi» on the card.
    func dismissCut() {
        cut = nil
        controller?.dismissInterruption()
        showLater()
        tellWaiting()
    }

    /// Closed files: to the queue at once, then to the gallery. The copy does
    /// not hold the camera: a new recording may already be running.
    private func handOver(_ items: [StoredRecording]) async {
        await model.queueCameraRecordings()
        let left = items.filter { !model.sendsRecording(startedAt: $0.startedAt) }
        wantCopies(of: left)
        let wanted = items.filter { $0.gallery != .off || left.contains($0) }.map(\.id)
        guard !wanted.isEmpty else { return }
        let previous = copying
        let save = parts.saveCopy
        copying = Task { [weak self] in
            await previous?.value
            var failed: [UUID] = []
            for id in wanted where await !save(id) { failed.append(id) }
            guard let self else { return }
            await model.freeLeftOutRecordings()
            countWaitingForCopy()
            guard let notice = copyNotice(leftOut: !left.isEmpty, failed: failed) else { return }
            later = notice
            isLaterAnAnswer = false
            showLater()
        }
    }

    /// Not under the card, a sheet or another screen: its seconds would pass
    /// with nobody reading it.
    func showLater() {
        guard isInSight, let notice = later else { return }
        later = nil
        if isLaterAnAnswer { show(notice) } else { tell(notice) }
    }

    var isInSight: Bool { !isClean && isInFront }

    /// Open, and not about to be closed for another screen.
    var isInUse: Bool { isOpen && wanted }

    /// The camera works, with no sheet, question or other screen over it.
    var isInFront: Bool {
        cut == nil && model.sheet == nil && sceneIsActive && isInUse && !scannerIsShown && !model.isScannerOpen
            && !model.isEveningMode
    }

    // MARK: - Gallery copy

    func save(to target: SaveTarget) {
        controller?.setTarget(target)
        countWaitingForCopy()
    }

    /// At launch, and when the Photos permission comes back.
    func finishCopies() async {
        wantCopies(of: leftOutMovies)
        await parts.finishCopies()
        await model.freeLeftOutRecordings()
        countWaitingForCopy()
    }

    private func countWaitingForCopy() {
        guard let store = parts.store else { return }
        onlyInApp = leftOutMovies.count { item in
            if case .saved = item.gallery { return false }
            return true
        }
        waitingForCopy = store.forRegia.filter { item in
            guard item.delivered, item.state == .finished, store.hasMovie(item.id) else { return false }
            return switch item.gallery {
            case .wanted, .started, .failed: true
            case .off, .saved: false
            }
        }.map(\.id)
    }

    /// The operator said yes to losing these movies: the regia has them.
    func freeWaitingForCopy(_ ids: [UUID]) async {
        // One may be on its way to the gallery right now.
        await copied()
        countWaitingForCopy()
        let before = waitingForCopy.count
        for id in waitingForCopy where ids.contains(id) { parts.store?.deleteMovie(id) }
        countWaitingForCopy()
        model.toast.show(
            CameraWords.freed(before - waitingForCopy.count), .done)
        await space.refresh()
        freeBytes = space.bytes
    }

    // MARK: - Choices

    func select(lens id: String) async {
        guard let controller, let lens = controller.capabilities.lens(id), id != controller.lensID else {
            // A second tap: back to the lens as it is.
            await controller?.setZoom(1)
            return
        }
        guard controller.canSelect(lens: id) else {
            let fps = controller.active?.fps ?? 0
            show(
                CameraNotice(
                    tone: .warning, title: String(localized: "\(CameraWords.lens(lens.zoom)) non disponibile adesso"),
                    detail: controller.refusal(forLens: id)?.text
                        ?? String(localized: "Stai registrando a \(String(fps)) fps e questo obiettivo non ci arriva.")))
            return
        }
        focusMark = nil
        if await !controller.select(lens: id) { showRefusal() }
    }

    func change(_ edit: (inout CameraSettings) -> Void) async {
        if await controller?.change(edit) == false { showRefusal() }
    }

    /// The value of a slider: many come, the camera gets the latest of each.
    func slide(_ slider: String, _ edit: @escaping (inout CameraSettings) -> Void) {
        slides.removeAll { $0.slider == slider }
        slides.append((slider, edit))
        guard sliding == nil else { return }
        // The picture of before is kept before anything changes. Taken now:
        // waiting for a letting go that waits for this would never end.
        let touch = touching
        sliding = Task {
            await touch?.value
            while !slides.isEmpty {
                let next = slides.removeFirst()
                await change(next.edit)
            }
            sliding = nil
        }
    }

    /// The last value of every slider is in the camera, or was refused.
    func slid() async {
        await sliding?.value
    }

    func showRefusal() {
        answer(
            CameraNotice(
                tone: .bad, title: String(localized: "Non cambiato"),
                detail: controller?.refusal?.text ?? String(localized: "La fotocamera non ha accettato questa scelta.")))
    }

    /// What an action did, where the operator is looking: a sheet covers the
    /// notices of the camera, and the message of the app is over it.
    func answer(_ notice: CameraNotice) {
        if model.sheet != nil {
            model.toast.show(notice.spoken, notice.tone == .good ? .done : .refused)
        } else {
            show(notice)
        }
    }

    private func followPanel(from old: Panel?) {
        if old == .lut { controller?.compareLUT(false) }
        if old == .pro {
            holding?.cancel()
            controller?.endAdjusting()
        }
        watchValues(panel == .pro, for: "panel")
    }

    func focus(at point: SIMD2<Double>, locked: Bool) async {
        let mark = FocusMark(point: point, isLightOnly: controller?.isFixed(.focus) ?? false)
        focusMark = mark
        wasFocusLocked = locked
        await controller?.focus(at: point, locked: locked)
        hideFocus?.cancel()
        guard !locked else { return }
        hideFocus = Task { [weak self, seconds = min(parts.messageSeconds, 1.5)] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self, focusMark == mark else { return }
            focusMark = nil
        }
    }

    /// The padlock: locks where the focus is (the middle, if nowhere), or
    /// gives focus and exposure back to iOS.
    func toggleFocusLock() async {
        guard let controller else { return }
        if controller.isFocusLocked {
            focusMark = nil
            await controller.focus(at: nil, locked: false)
        } else {
            await focus(at: focusMark?.point ?? SIMD2(0.5, 0.5), locked: true)
        }
    }

    static let maxZoom = 10.0

    /// A pinch sends many values: the camera gets the latest one.
    func zoom(to factor: Double) {
        let isRunning = zoomWanted != nil
        zoomWanted = min(max(1, factor), Self.maxZoom)
        guard !isRunning else { return }
        Task {
            while let next = zoomWanted {
                await controller?.setZoom(next)
                if zoomWanted == next { zoomWanted = nil }
            }
        }
    }

    // MARK: - Following

    /// Runs `changed` whenever something it looks at is another.
    private func track() {
        withObservationTracking {
            _ = (model.sheet, model.isScannerOpen, model.isEveningMode, model.connection)
            _ = (model.isSendingPausedForHeat, model.record, model.usesRegia)
            guard let controller else { return }
            _ = (controller.state, controller.heat, controller.lastClosed, controller.active)
            _ = (controller.frameRateLimit, controller.startFailed, controller.book, controller.isFocusLocked)
            _ = (controller.isLUTMissing, controller.luts)
            _ = (controller.storage.takeNotice, controller.storage.earlierNotice, controller.storage.driveWord)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                track()
                changed()
            }
        }
    }

    private func changed() {
        updateLife()
        if let known = model.label { label = known }
        if model.connection == .notPaired || model.connection == .off { label = nil }
        model.isCameraRecording = isStarting || isRecording
        // Locked by `record`, to the way the screen was then.
        if !isStarting, !isRecording { ScreenOrientation.lock(to: nil) }
        followShape()
        followClosed()
        followStorage()
        followTroubles()
        followRate()
        followFocus()
        followLUT()
        showLater()
        tellWaiting()
        Task { await syncHeat() }
    }

    private func followClosed() {
        guard let controller, controller.lastClosed != seenClosed else { return }
        seenClosed = controller.lastClosed
        guard let closed = seenClosed else { return }
        if closed.cause == nil {
            later = savedNotice(closed)
            isLaterAnAnswer = true
            showLater()
        } else {
            cut = closed
            showControls()
            withdrawUndo()
            clearMessage()
            panel = nil
            model.sheet = nil
        }
    }

    /// The camera let the lock go (another lens or format): its square too.
    private func followFocus() {
        let isLocked = controller?.isFocusLocked ?? false
        if wasFocusLocked, !isLocked { focusMark = nil }
        wasFocusLocked = isLocked
    }

    /// Said once for each LUT; the pill goes on saying it.
    private func followLUT() {
        guard let controller, isOpen else { return }
        let id = controller.isLUTMissing ? controller.book.current.lutID : nil
        guard id != seenMissingLUT else { return }
        seenMissingLUT = id
        // The other one is not in use any more.
        waitingNotices.removeAll { $0 == missingLUTNotice }
        if unread == missingLUTNotice { unread = nil }
        guard let id else { return }
        let isThere = controller.luts.contains { $0.id == id }
        let notice = CameraNotice(
            tone: .bad,
            title: isThere
                ? String(localized: "Il LUT «\(controller.lutName(id))» non si può leggere")
                : String(localized: "Il LUT scelto non c'è più"),
            detail: isThere
                ? String(localized: "Si registra senza LUT. Importalo di nuovo o scegline un altro.")
                : String(localized: "Si registra senza LUT. Scegline un altro."))
        missingLUTNotice = notice
        waitingNotices.append(notice)
        tellWaiting()
    }

    private func followRate() {
        guard let controller, let active = controller.active, isOpen else { return }
        let settings = controller.book.current
        let rate = controller.frameRateLimit == nil ? nil : "\(active.lensID) \(active.fps) \(settings.wantedFPS)"
        if rate != seenRate {
            seenRate = rate
            // The open panel says it already.
            if rate != nil, !isFormatOpen, let detail = CameraWords.lowerRate(controller) {
                tell(CameraNotice(tone: .warning, title: String(localized: "Si registra a \(String(active.fps)) fps"), detail: detail))
            }
        }
        let steady = !controller.isStabilizationOffForRate
        if steady != seenSteady {
            seenSteady = steady
            if !steady {
                tell(
                    CameraNotice(
                        tone: .warning, title: String(localized: "A \(String(active.fps)) fps la stabilizzazione è spenta"),
                        detail: String(localized: "Torna da sola a 60 fps o meno.")))
            }
        }
    }

    /// The pause may be a moment away (`syncHeat`): the words never say «in
    /// invio» meanwhile.
    var isTooHotToSend: Bool { model.isSendingPausedForHeat || wantsHeatPause }

    private var wantsHeatPause: Bool { model.usesRegia && isOpen && wanted && (controller?.heat ?? .normal) != .normal }

    /// Sending waits while the phone is hot and the camera works.
    private func syncHeat() async {
        let hot = wantsHeatPause
        // Off screen the model takes the pause away: not put back there.
        guard hot != model.isSendingPausedForHeat, !hot || sceneIsActive else { return }
        await model.setSendingPausedForHeat(hot)
    }

    private func startPulse() {
        pulse?.cancel()
        pulse = Task { [weak self] in
            var seconds = 0
            while !Task.isCancelled {
                guard let self else { return }
                if seconds % 5 == 0 { await space.refresh() }
                await beat()
                seconds += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Once a second while the camera is open.
    func beat() async {
        if freeBytes != space.bytes { freeBytes = space.bytes }
        await controller?.tick()
        followTroubles()
        await syncHeat()
        let now = parts.battery()
        if now != battery { battery = now }
        warnBattery()
    }

    /// At 20 % and at 10 %, once each.
    private func warnBattery() {
        // Said when it can be read.
        guard let battery, !isClean else { return }
        if battery.isCharging || battery.percent > 20 { warnedBattery = [] }
        guard !battery.isCharging, let level = [10, 20].first(where: { battery.percent <= $0 }),
            warnedBattery.insert(level).inserted
        else { return }
        // At 9 % the warning of 20 % has nothing to add.
        warnedBattery.insert(20)
        batteryNotice = CameraNotice(
            tone: level == 10
                ? .bad
                : .warning, title: String(localized: "Batteria al \(ScreenFormat.percent(whole: battery.percent))"),
            detail: String(localized: "Collega il telefono alla carica."))
        hideBattery?.cancel()
        hideBattery = Task { [weak self, seconds = parts.messageSeconds * 2] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.batteryNotice = nil }
        }
    }

    /// The way back, for a few seconds.
    func offer(_ undo: PresetBook.Undo, _ notice: CameraNotice) {
        withdrawUndo()
        clearMessage()
        pendingUndo = undo
        undoNotice = notice
        UIAccessibility.post(notification: .announcement, argument: notice.spoken)
        hideUndo = Task { [weak self, seconds = parts.undoSeconds] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            withdrawUndo()
            tellWaiting()
        }
    }

    func withdrawUndo() {
        hideUndo?.cancel()
        pendingUndo = nil
        undoNotice = nil
    }
}

/// The time iOS gives to finish something after the app left the screen.
@MainActor
final class BackgroundTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "cutman.camera.close") { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
