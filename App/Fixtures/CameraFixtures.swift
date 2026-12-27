#if DEBUG
    import AVFoundation
    import CoreMedia
    import CoreVideo
    import CutmanAppModel
    import CutmanCamera
    import CutmanTransfer
    import Foundation
    import SwiftUI
    import UIKit

    /// A camera for the simulator, which has none: the lenses of an iPhone
    /// with three of them, and real (black) files.
    final class FixtureCamera: CaptureDriving, @unchecked Sendable {
        // @unchecked: every `private var` is touched only under `lock`.
        let events: AsyncStream<CaptureEvent>
        let capabilities: CameraCapabilities
        private let send: AsyncStream<CaptureEvent>.Continuation
        private let lock = NSLock()
        private var running: (recorder: TakeRecorder, since: Date)?
        /// Seconds in the files already (`write`).
        private var rolled: Double?
        private var mode = StabilizationMode.off
        private var shown = FixtureLook()
        private var changes = 0
        private var used = CameraSettings()
        private var hears = false
        private var isRunning = false
        /// The last one asked.
        var preview: PreviewSetup { look.setup }
        var look: FixtureLook { lock.withLock { shown } }
        /// Another number when `look` is another.
        var revision: Int { lock.withLock { changes } }
        /// What the microphone hears.
        var levels: [AudioLevel] {
            get { lock.withLock { hears ? sound : [] } }
            set { lock.withLock { sound = newValue } }
        }
        private var sound = [AudioLevel(decibels: -18, isClipping: false), AudioLevel(decibels: -22, isClipping: false)]
        private let now: @Sendable () -> Date
        /// It does not start, until this is `nil`.
        var failing: NSError? { get { lock.withLock { broken } } set { lock.withLock { broken = newValue } } }
        private var broken = Fixture.brokenCamera
        /// How the phone is held, in degrees; `nil` = it does not say.
        var held: Int? { get { lock.withLock { hold } } set { lock.withLock { hold = newValue } } }
        private var hold: Int?

        /// - Parameter hasLog: every lens gives Apple Log and HDR, whatever the rate.
        init(hasLog: Bool = false, now: @escaping @Sendable () -> Date) {
            self.now = now
            (events, send) = AsyncStream.makeStream()
            capabilities = CameraCapabilities(
                lenses: [
                    Self.lens("ultra", 0.5, top: 60), Self.lens("wide", 1, top: 120), Self.lens("wide@2", 2, top: 60),
                    Self.lens("tele", 5, top: 60),
                ].map {
                    LensCapability(
                        id: $0.id, zoom: $0.zoom, formats: $0.formats, logFormats: hasLog ? $0.formats : [],
                        hdrFormats: hasLog ? $0.formats : [])
                })
        }

        private static func lens(_ id: String, _ zoom: Double, top: Double) -> LensCapability {
            LensCapability(
                id: id, zoom: zoom,
                formats: VideoResolution.allCases.map {
                    FormatCapability(
                        resolution: $0, frameRates: [1...top], iso: 34...3072, exposure: 0.00002...1,
                        stabilization: StabilizationMode.allCases)
                })
        }

        func happen(_ event: CaptureEvent) { send.yield(event) }

        func configure(lens id: String, settings: CameraSettings, fps: Int, audio: Bool) async throws -> ActiveCapture {
            guard let format = capabilities.format(lens: id, resolution: settings.resolution, fps: fps) else {
                throw CaptureError.notSupported
            }
            let used = settings.fitted(to: format, fps: fps).stabilization
            lock.withLock { mode = used }
            follow(settings)
            return ActiveCapture(
                lensID: id, fps: fps, resolution: settings.resolution, stabilization: used, hasAudio: audio)
        }

        /// The real one takes a moment.
        func start() async throws {
            if Fixture.cameraDelay > 0 { try? await Task.sleep(for: .seconds(Fixture.cameraDelay)) }
            if let error = lock.withLock({ broken }) { throw error }
            lock.withLock { isRunning = true }
            layer?.start { [weak self] in self?.look }
        }
        func stop() async {
            lock.withLock { isRunning = false }
            layer?.stop()
        }
        /// The picture through the layer of the real camera.
        let layer = Fixture.wantsLayer ? FixtureFrames() : nil
        func setLUT(_ table: CubeLUT?, intensity: Float, inVideo: Bool) throws {
            lock.withLock {
                shown.table = table
                shown.intensity = intensity
                changes += 1
            }
        }

        func apply(_ settings: CameraSettings) async -> Bool {
            follow(settings)
            return true
        }

        private func follow(_ settings: CameraSettings) {
            lock.withLock {
                used = settings
                let now = Self.values(settings)
                shown.light = .init(gain: (now.iso / 640).squareRoot(), kelvin: Float(now.white.kelvin))
                changes += 1
            }
        }

        /// What iOS would choose, where the operator did not.
        private static func values(_ settings: CameraSettings) -> CameraReadout {
            CameraReadout(
                iso: settings.iso.value ?? 640, shutter: settings.shutter.value ?? 0.01,
                lensPosition: settings.focus.value ?? 0.45,
                white: settings.whiteBalance.value ?? WhiteBalance(kelvin: 5000, tint: 0))
        }

        /// Nothing while it is closed, like the real one.
        func readout() async -> CameraReadout? { lock.withLock { isRunning ? Self.values(used) : nil } }

        func setAudioMeter(_ on: Bool) { lock.withLock { hears = on } }
        func audioLevels() -> [AudioLevel] { levels }

        func startRecording(rotation: Int, take: Take) async throws {
            let recorder = try TakeRecorder(take) { _ in .init(width: 640, height: 360, fps: 30, rotation: rotation) }
            guard await recorder.opened() else {
                _ = await recorder.finish()
                throw CaptureError.noFile
            }
            let since = now()
            lock.withLock {
                running = (recorder, since)
                rolled = nil
            }
        }

        /// The files are this long, now.
        func write(until seconds: Double) {
            if let recorder = lock.withLock({ running?.recorder }) { write(until: seconds, to: recorder) }
        }

        private func write(until seconds: Double, to recorder: TakeRecorder) {
            guard let frame = try? Self.black() else { return }
            if lock.withLock({ rolled }) == nil { try? recorder.append(standard: frame, original: frame, at: .zero) }
            try? recorder.append(
                standard: frame, original: frame, at: CMTime(seconds: seconds, preferredTimescale: 600))
            lock.withLock { rolled = seconds }
        }

        func stopRecording() async -> TakeRecorder.Outcome {
            let ended = lock.withLock {
                defer { running = nil }
                return running
            }
            guard let (recorder, since) = ended else { return .init() }
            // The first and the last frame: a file as long as it looked.
            write(until: max((lock.withLock { rolled } ?? 0) + 1, now().timeIntervalSince(since)), to: recorder)
            return await recorder.finish()
        }

        private static func black() throws -> CVPixelBuffer {
            var made: CVPixelBuffer?
            CVPixelBufferCreate(
                nil, 640, 360, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &made)
            guard let made else { throw CaptureError.notSupported }
            return made
        }

        func setPreview(_ setup: PreviewSetup) {
            lock.withLock {
                if setup.split == .before, shown.setup.split != .before { shown.before = shown.light }
                shown.setup = setup
                changes += 1
            }
        }
        func setZoom(_ factor: Double) async -> Double { min(max(1, factor), 10) }
        func focus(at point: SIMD2<Double>?, locked: Bool) async {}
        func activeStabilization() async -> StabilizationMode { lock.withLock { mode } }
        func captureRotation() async -> Int? {
            if let held { return held }
            return Fixture.followsHand ? await Fixture.hand : nil
        }
    }

    /// Frames as the sensor gives them, ten a second, for the layer.
    final class FixtureFrames: PictureSource, @unchecked Sendable {
        // @unchecked: everything belongs to `queue`.
        private let queue = DispatchQueue(label: "fixture.frames")
        private let feed = PictureFeed()
        private var timer: (any DispatchSourceTimer)?
        private var drawn: (rotation: Int, frame: CVPixelBuffer)?

        func show(on renderer: AVSampleBufferVideoRenderer?) {
            nonisolated(unsafe) let renderer = renderer
            queue.async { self.feed.show(on: renderer) }
        }

        func start(_ look: @escaping @Sendable () -> FixtureLook?) {
            queue.async {
                self.timer?.cancel()
                let timer = DispatchSource.makeTimerSource(queue: self.queue)
                timer.schedule(deadline: .now(), repeating: .milliseconds(100))
                timer.setEventHandler { [weak self] in
                    guard let self, let look = look() else { return }
                    let rotation = look.setup.rotation
                    if drawn?.rotation != rotation {
                        drawn = FixtureScene.sensorFrame(rotation: rotation, light: look.light).map { (rotation, $0) }
                    }
                    if let drawn { feed.show(drawn.frame, at: CMClockGetTime(CMClockGetHostTimeClock())) }
                }
                self.timer = timer
                timer.resume()
            }
        }

        func stop() {
            queue.async {
                self.timer?.cancel()
                self.timer = nil
            }
        }
    }

    /// Values a fixture changes while it is on screen.
    private final class FixtureDial: @unchecked Sendable {
        // @unchecked: every member is touched only under `lock`.
        private let lock = NSLock()
        private var back = 0.0
        private var isRefused = false
        /// Seconds the clock is behind: how long a recording has been running.
        var behind: Double { get { lock.withLock { back } } set { lock.withLock { back = newValue } } }
        var refused: Bool { get { lock.withLock { isRefused } } set { lock.withLock { isRefused = newValue } } }
        var now: Date { Date().addingTimeInterval(-behind) }
    }

    extension Fixture {
        /// Turns the screen (`-cutmanLandscape YES`): there is no hand to do it.
        static let wantsLandscape = UserDefaults.standard.bool(forKey: "cutmanLandscape")

        /// The camera feels how the simulator is held (`-cutmanHold YES`),
        /// whatever the screen does.
        static let followsHand = UserDefaults.standard.bool(forKey: "cutmanHold")
        @MainActor
        static var hand: Int {
            if !UIDevice.current.isGeneratingDeviceOrientationNotifications {
                UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            }
            return switch UIDevice.current.orientation {
            // Turned to its left, the screen is `landscapeRight`.
            case .landscapeLeft: 0
            case .landscapeRight: 180
            default: 90
            }
        }

        /// The camera takes its time to open (`-cutmanCameraDelay 1.5`).
        static let cameraDelay = UserDefaults.standard.double(forKey: "cutmanCameraDelay")
        /// It never opens, with this code (`-cutmanCameraBroken 11819` = -11819).
        static var brokenCamera: NSError? {
            let code = UserDefaults.standard.integer(forKey: "cutmanCameraBroken")
            return code == 0 ? nil : NSError(domain: AVFoundationErrorDomain, code: -code)
        }
        /// The picture goes through `CameraPreview`, as on a phone
        /// (`-cutmanLayer YES`): whole, without looks nor comparisons.
        static let wantsLayer = UserDefaults.standard.bool(forKey: "cutmanLayer")

        /// `-cutmanButtons volume`: a phone without Camera Control; `none`: iOS 17.1.
        static var phoneButtons: PhoneButtons {
            let asked = UserDefaults.standard.string(forKey: "cutmanButtons")
            return PhoneButtons(canListen: asked != "none", hasCameraControl: asked == nil)
        }

        /// `-cutmanCover YES`: the card leaves the screen and comes back.
        static let coversOnce = UserDefaults.standard.bool(forKey: "cutmanCover")

        /// Every fixture has the false camera: none opens a real one, nor asks
        /// a permission.
        @MainActor
        func makeCamera(_ model: AppModel) -> CameraHost {
            let dial = FixtureDial()
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("fixture-camera-\(UUID().uuidString)")
            let answer: CameraPermissions.Answer =
                self == .cameraPermissions ? .notAsked : self == .cameraRefused ? .denied : .granted
            let free: Int64 = self == .cameraLowSpace ? 6_000_000_000 : 84_000_000_000
            let noPhotos = self == .cameraNoPhotos
            let store = try? RecordingStore(root: root)
            if noPhotos, let store { Self.fillWithoutCopies(store) }
            let ssd = self == .cameraSSD ? FixtureSSD.requested : .absent
            let drive = ssd.makeDrive()
            let library = Self.library(root.appendingPathComponent("LUT"), hasDamaged: rawValue.hasPrefix("settingsLUT") || self == .cameraLUTMissing)
            let host = CameraHost(
                model: model,
                parts: CameraParts(
                    makeDriver: { [hasLog = self == .cameraSSD] in FixtureCamera(hasLog: hasLog, now: { dial.now }) },
                    makeLibrary: { library }, store: store,
                    journal: store.map { CameraJournal(folder: $0.root) }, drives: drive ?? SystemDrives(),
                    saveCopy: { _ in !noPhotos },
                    permissions: CameraPermissions(
                        answer: { noPhotos && $0 == .photos ? .denied : answer }, ask: { _ in }),
                    memory: InMemoryKeyValueStore(), freeSpace: { free }, totalSpace: { 256_000_000_000 },
                    battery: { BatteryReading(percent: 78, isCharging: false) }, now: { dial.now },
                    messageSeconds: ssd.messageSeconds,
                    undoSeconds: 60, compareSeconds: self == .cameraKelvin ? 60 : 2, phoneButtons: Self.phoneButtons),
                label: self == .cameraNoRegia ? "CAM2" : nil)
            let fixture = self
            Task { @MainActor in
                if Self.wantsLandscape { await Self.turn() }
                if fixture.isCamera { await fixture.play(host, dial) }
            }
            return host
        }

        /// Three delivered recordings, never copied to the gallery.
        private static func fillWithoutCopies(_ store: RecordingStore) {
            for minute in 1...3 {
                guard let item = try? store.begin(at: Date().addingTimeInterval(Double(-60 * minute)), galleryCopy: true)
                else { continue }
                try? Data([1]).write(to: store.movieURL(item.id))
                try? store.finish(item.id)
                try? store.setGallery(item.id, .failed)
                if !UserDefaults.standard.bool(forKey: "cutmanRegiaOff") { try? store.markDelivered(item.id) }
            }
        }

        /// - Parameter hasDamaged: one more, whose file went bad.
        private static func library(_ root: URL, hasDamaged: Bool) -> LUTLibrary? {
            guard let library = try? LUTLibrary(root: root) else { return nil }
            fill(library)
            guard hasDamaged, let item = try? library.add(LUTRecipe().table(), named: "palazzetto_vecchio", origin: .imported)
            else { return library }
            try? Data([1, 2, 3]).write(to: root.appendingPathComponent("\(item.id).lut"))
            return try? LUTLibrary(root: root)
        }

        /// One made here and one imported (O2, O6).
        private static func fill(_ library: LUTLibrary) {
            var recipe = LUTRecipe()
            recipe.contrast = 30
            recipe.temperature = -25
            _ = try? library.add(recipe.table(), named: "Il mio 1", origin: .created, at: Date().addingTimeInterval(-60))
            recipe.contrast = 10
            recipe.temperature = 45
            _ = try? library.add(recipe.table(), named: "arena_33", origin: .imported)
        }

        /// A `.cube` as another program writes it, whole or cut short.
        private static func cubeFile(isWhole: Bool) -> URL {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("arena_34.cube")
            var recipe = LUTRecipe()
            recipe.contrast = 25
            recipe.temperature = 60
            let whole = recipe.table().cubeFile(title: "arena_34")
            try? (isWhole ? whole : whole.prefix(whole.count / 2 / 27 * 27)).write(to: file)
            return file
        }

        /// Those of O7: «Interno» is the one in use.
        @MainActor
        private static func makePresets(_ host: CameraHost) async {
            func make(_ name: String, _ edit: (inout CameraSettings) -> Void) async {
                await host.change(edit)
                _ = await host.controller?.use { _ = try? $0.create(named: name) }
            }
            await make("Ingressi") {
                $0.resolution = .hd1080
                $0.lutID = BuiltInLUT.warm.rawValue
            }
            await make("Interviste") {
                $0.resolution = .uhd4K
                $0.iso = .fixed(400)
                $0.lutID = nil
            }
            await make("Interno") {
                $0.iso = .fixed(640)
                $0.shutter = .fixed(1 / 100)
                $0.lutID = BuiltInLUT.contrast.rawValue
            }
        }

        @MainActor
        private static func turn() async {
            for _ in 0..<50 {
                let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                if let scene = scenes.first(where: { $0.activationState == .foregroundActive }) {
                    // The geometry may come late: the window tells it too.
                    let size = scene.windows.first?.bounds.size ?? .zero
                    if scene.effectiveGeometry.interfaceOrientation.isLandscape || size.width > size.height { return }
                    // Again until it turns: lost while a cover is opening.
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }

        /// `-cutmanPage light`: straight to a page.
        private static let wantedPage =
            UserDefaults.standard.string(forKey: "cutmanPage").flatMap(SettingsPage.init(rawValue:))

        @MainActor
        private static func openSettings(_ host: CameraHost, _ page: SettingsPage? = nil) {
            host.settingsPage = wantedPage ?? page
            host.model.sheet = .settings
        }

        /// The steps an operator would do.
        @MainActor
        private func play(_ host: CameraHost, _ dial: FixtureDial) async {
            guard self != .cameraPermissions, self != .cameraRefused else { return }
            for _ in 0..<100 where host.controller?.state != .ready || host.place.insets.top + host.place.insets.leading == 0 {
                try? await Task.sleep(for: .milliseconds(100))
            }
            // After the turn asked above: a recording holds the screen.
            try? await Task.sleep(for: .milliseconds(1200))
            let camera = host.driver as? FixtureCamera
            switch self {
            case .cameraRecording, .cameraHeat, .cameraLowSpace, .cameraInterrupted:
                dial.behind = 84
                await host.record()
                dial.behind = 0
                if self == .cameraRecording { await host.focus(at: SIMD2(0.5, 0.45), locked: true) }
                if self == .cameraHeat { camera?.happen(.pressure(.serious)) }
                if self == .cameraInterrupted { camera?.happen(.interrupted(.phoneCall)) }
            case .cameraInCall:
                host.parts.calls.set(true)
                camera?.happen(.sessionFailed([ErrorCause(domain: NSOSStatusErrorDomain, code: 561_017_449, text: "")]))
            case .cameraNotSending:
                await host.record()
                try? await Task.sleep(for: .milliseconds(1200))
                await host.toggleRecording()
            case .cameraFormat:
                host.isFormatOpen = true
                await host.select(lens: "tele")
                await host.change { $0.wantedFPS = 120 }
            case .cameraFast:
                await host.change { $0.wantedFPS = 120 }
            case .cameraLUT, .cameraCompare:
                await host.choose(lut: BuiltInLUT.warm.rawValue)
                host.panel = .lut
                if self == .cameraCompare { host.toggleCompare() }
            case .cameraPRO, .cameraPROFrozen:
                await host.change { $0.shutter = .fixed(1 / 100) }
                host.panel = .pro
                if self == .cameraPROFrozen {
                    host.touch(.iso)
                    host.slide("iso") { $0.iso = .fixed(1600) }
                } else {
                    host.control = .whiteBalance
                }
            case .cameraClean, .cameraCleanRecording:
                await host.choose(lut: BuiltInLUT.warm.rawValue)
                if self == .cameraCleanRecording { await host.record() }
                host.hideControls()
            case .cameraKelvin:
                host.panel = .pro
                host.control = .whiteBalance
                host.use(kelvin: 3200)
            case .cameraImport, .cameraImportBad:
                await host.choose(lut: BuiltInLUT.contrast.rawValue)
                host.importLUT(Self.cubeFile(isWhole: self == .cameraImport))
            case .cameraLUTMissing:
                let damaged = host.controller?.luts.first(where: \.isDamaged)?.id ?? "gone"
                await host.change { $0.lutID = damaged }
            case .cameraAids, .cameraAidsLoud:
                await host.choose(lut: BuiltInLUT.contrast.rawValue)
                host.controller?.setAids {
                    $0.peaking = true
                    $0.zebra = true
                    $0.audio = true
                }
                if self == .cameraAidsLoud {
                    camera?.levels = [AudioLevel(decibels: -0.2, isClipping: true)]
                    host.panel = .aids
                    host.show(
                        CameraNotice(
                            tone: .good, title: String(localized: "File sul supporto salvato"),
                            detail: String(localized: "Ora lo puoi staccare.")))
                }
            case .cameraCreate:
                host.createLUT()
                guard case .creating(let draft) = host.card else { return }
                let values: [(LUTRecipe.Slider, Int)] = [
                    (.contrast, 18), (.saturation, 24), (.temperature, 10), (.shadows, -8), (.lights, 6),
                ]
                for (slider, value) in values { host.adjust(draft, slider, to: value) }
                if Self.coversOnce {
                    // Another screen over it for a moment: a QR to scan again, «modalità serata».
                    try? await Task.sleep(for: .seconds(6))
                    host.model.isEveningMode = true
                    try? await Task.sleep(for: .seconds(6))
                    host.model.isEveningMode = false
                }
            case .settingsLUT, .settingsLUTDelete:
                let mine = host.controller?.luts.first { $0.name == "Il mio 1" }
                if self == .settingsLUTDelete {
                    await host.choose(lut: mine?.id)
                    _ = await host.controller?.use { _ = try? $0.create(named: "Preset 5") }
                    host.firstDelete = mine?.name
                }
                if self == .settingsLUT { await host.choose(lut: BuiltInLUT.contrast.rawValue) }
                host.settingsPage = .lut
                host.model.sheet = .settings
            case .cameraPresets, .cameraPresetNew, .cameraPresetUndo, .settingsPresets:
                await Self.makePresets(host)
                await host.change { $0.iso = .fixed(1600) }
                if self == .cameraPresets { host.panel = .presets }
                if self == .cameraPresetNew { host.askNewPreset() }
                if self == .cameraPresetUndo, let first = host.controller?.book.presets.first { await host.use(first) }
                if self == .settingsPresets {
                    host.settingsPage = .preset
                    host.model.sheet = .settings
                }
            case .cameraSettings, .cameraNoPhotos:
                if self == .cameraSettings {
                    await Self.makePresets(host)
                    await host.change { $0.iso = .fixed(1600) }
                }
                Self.openSettings(host, self == .cameraNoPhotos ? .file : nil)
            case .cameraSSD:
                await FixtureSSD.requested.play(host) {
                    dial.behind = 84
                    await host.record()
                    dial.behind = 0
                }
                if Self.wantedPage != nil { Self.openSettings(host) }
                await DriveVideosFixture.requested?.play(host)
            default:
                break
            }
        }
    }
#endif
