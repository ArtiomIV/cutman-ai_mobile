#if DEBUG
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
        // @unchecked: `running`, `mode` and `setup` are touched only under `lock`.
        let events: AsyncStream<CaptureEvent>
        let capabilities: CameraCapabilities
        private let send: AsyncStream<CaptureEvent>.Continuation
        private let lock = NSLock()
        private var running: (recorder: SegmentedRecorder, since: Date)?
        private var mode = StabilizationMode.off
        private var setup = PreviewSetup()
        /// The last one asked.
        var preview: PreviewSetup { lock.withLock { setup } }
        private let now: @Sendable () -> Date

        init(now: @escaping @Sendable () -> Date) {
            self.now = now
            (events, send) = AsyncStream.makeStream()
            capabilities = CameraCapabilities(
                lenses: [
                    Self.lens("ultra", 0.5, top: 60), Self.lens("wide", 1, top: 120), Self.lens("wide@2", 2, top: 60),
                    Self.lens("tele", 5, top: 60),
                ])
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
            return ActiveCapture(
                lensID: id, fps: fps, resolution: settings.resolution, stabilization: used, hasAudio: audio)
        }

        func start() async {}
        func stop() async {}
        func setLUT(_ table: CubeLUT?, intensity: Float, inVideo: Bool) throws {}

        func startRecording(
            rotation: Int, limit: Int64, newFile: @escaping @Sendable (_ index: Int) throws -> URL
        ) async throws {
            let recorder = try SegmentedRecorder { index in
                try MovieWriter(
                    url: try newFile(index), format: .init(width: 640, height: 360, fps: 30, rotation: rotation))
            }
            let since = now()
            lock.withLock { running = (recorder, since) }
        }

        func stopRecording() async -> [SegmentedRecorder.Outcome] {
            let ended = lock.withLock {
                defer { running = nil }
                return running
            }
            guard let (recorder, since) = ended else { return [] }
            // The first and the last frame: a file as long as it looked.
            if let frame = try? Self.black() {
                let seconds = max(1, now().timeIntervalSince(since))
                try? recorder.append(frame, at: .zero)
                try? recorder.append(frame, at: CMTime(seconds: seconds, preferredTimescale: 600))
            }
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

        func setPreview(_ setup: PreviewSetup) { lock.withLock { self.setup = setup } }
        func setZoom(_ factor: Double) async -> Double { min(max(1, factor), 10) }
        func focus(at point: SIMD2<Double>?, locked: Bool) async {}
        func activeStabilization() async -> StabilizationMode { lock.withLock { mode } }
        func captureRotation() async -> Int? { nil }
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
            let host = CameraHost(
                model: model,
                parts: CameraParts(
                    makeDriver: { FixtureCamera(now: { dial.now }) }, store: store,
                    saveCopy: { _ in !noPhotos },
                    permissions: CameraPermissions(
                        answer: { noPhotos && $0 == .photos ? .denied : answer }, ask: { _ in }),
                    memory: InMemoryKeyValueStore(), freeSpace: { free },
                    battery: { BatteryReading(percent: 78, isCharging: false) }, now: { dial.now }, messageSeconds: 60),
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
                try? store.markDelivered(item.id)
            }
        }

        @MainActor
        private static func turn() async {
            for _ in 0..<50 {
                let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                if let scene = scenes.first(where: { $0.activationState == .foregroundActive }) {
                    if scene.effectiveGeometry.interfaceOrientation.isLandscape { return }
                    // Again until it turns: lost while a cover is opening.
                    scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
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
            case .cameraFormat:
                host.isFormatOpen = true
                await host.select(lens: "tele")
                await host.change { $0.wantedFPS = 120 }
            case .cameraFast:
                await host.change { $0.wantedFPS = 120 }
            case .cameraSettings, .cameraNoPhotos:
                host.sheet = .settings
            default:
                break
            }
        }
    }

    /// Two boxers in a ring, as in the sketches.
    struct FixturePicture: View {
        var body: some View {
            Canvas { context, size in
                let w = size.width
                let h = size.height
                let floor = h * (w > h ? 0.64 : 0.58)
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.03, green: 0.03, blue: 0.09)))
                context.fill(
                    Path(CGRect(x: 0, y: floor, width: w, height: h - floor)),
                    with: .color(Color(red: 0.79, green: 0.75, blue: 0.66)))
                for (index, color) in [Color.white, .red, .white].enumerated() {
                    let y = floor - h * 0.25 + Double(index) * h * 0.08
                    context.fill(Path(CGRect(x: 0, y: y, width: w, height: 3)), with: .color(color.opacity(0.8)))
                }
                let unit = min(w * 0.5, h) * 0.1
                for (side, color) in [(-1.0, Color.red), (1.0, Color.blue)] {
                    let x = w / 2 + side * unit * 1.7
                    let top = floor - unit * 3
                    let skin = Color(red: 0.75, green: 0.45, blue: 0.27)
                    context.fill(Path(ellipseIn: CGRect(x: x - unit / 2, y: top, width: unit, height: unit)), with: .color(skin))
                    context.fill(
                        Path(roundedRect: CGRect(x: x - unit * 0.7, y: top + unit, width: unit * 1.4, height: unit * 1.8), cornerRadius: 6),
                        with: .color(skin))
                    context.fill(
                        Path(roundedRect: CGRect(x: x - unit * 0.8, y: top + unit * 2.7, width: unit * 1.6, height: unit * 1.3), cornerRadius: 5),
                        with: .color(color))
                    for leg in [-0.45, 0.45] {
                        context.fill(
                            Path(roundedRect: CGRect(x: x + leg * unit - unit * 0.2, y: top + unit * 4, width: unit * 0.4, height: unit * 1.5), cornerRadius: 4),
                            with: .color(skin))
                    }
                    context.fill(
                        Path(ellipseIn: CGRect(x: w / 2 + side * unit * 0.35 - unit * 0.35, y: top + unit * 1.1, width: unit * 0.7, height: unit * 0.7)),
                        with: .color(color))
                }
            }
            .accessibilityHidden(true)
        }
    }
#endif
