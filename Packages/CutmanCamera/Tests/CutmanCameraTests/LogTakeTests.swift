import AVFoundation
import Foundation
import Testing

@testable import CutmanCamera

/// Every picture of a movie, decoded.
private func pictures(_ url: URL) async throws -> [CVPixelBuffer] {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
        track: track,
        outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
    reader.add(output)
    reader.startReading()
    var all: [CVPixelBuffer] = []
    while let sample = output.copyNextSampleBuffer() {
        if let picture = CMSampleBufferGetImageBuffer(sample) { all.append(picture) }
    }
    #expect(reader.status == .completed)
    return all
}

/// The controller with the real files of a Log on a drive.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct LogTakeTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("log-\(UUID().uuidString)")
    private let outside = Outside()
    private let drives = FakeDrives()

    /// Set to a Log on the drive.
    private func opened(_ store: RecordingStore, regia: Bool) async throws -> CameraController {
        let lenses = CameraCapabilities.twoLenses.lenses.map {
            LensCapability(id: $0.id, zoom: $0.zoom, formats: $0.formats, logFormats: $0.formats)
        }
        let driver = FakeDriver(CameraCapabilities(lenses: lenses))
        driver.framesToFilm = 45
        try drives.plug()
        var environment = outside.environment
        environment.drives = drives
        environment.mustCopyToGallery = { !regia }
        let camera = CameraController(driver: driver, store: store, environment: environment)
        await camera.open(camera: true, microphone: true)
        #expect(await camera.change { $0.saveFormat = .log })
        camera.setTarget(.drive(id: "T7", name: "Samsung T7"))
        return camera
    }

    /// Only what «Salva» says, where «Dove salvare» says; without the drive,
    /// the gallery.
    @Test func withoutTheRegia() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RecordingStore(root: root)
        let camera = try await opened(store, regia: false)
        #expect(!camera.copiesToGallery)
        await camera.record(rotation: 0)
        await camera.stop()
        #expect(store.all.isEmpty && store.originals.map(\.kind.format) == [.log] && outside.recorded.isEmpty)
        #expect(camera.lastClosed?.files == 1 && camera.lastClosed?.problem == nil)
        // A Standard on the phone can always be sent by hand, later.
        drives.pull()
        await camera.tick()
        #expect(await camera.change { $0.saveFormat = .standard })
        #expect(camera.copiesToGallery && !camera.galleryCopy)
        await camera.record(rotation: 0)
        await camera.stop()
        #expect(store.all.map(\.gallery) == [.wanted] && outside.recorded.map(\.id) == store.all.map(\.id))
    }

    /// T16.27.C: a call, the heat, the space over...: both files are closed
    /// and readable, only the Standard goes to the queue, the cause is said.
    @Test(arguments: InterruptionTests.causes) func bothFilesAreClosed(_ cause: InterruptionCause) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RecordingStore(root: root)
        let camera = try await opened(store, regia: true)
        await camera.record(rotation: 0)
        #expect(camera.state == .recording)
        switch cause {
        case .phoneCall, .otherApp, .background: await camera.handle(.interrupted(cause))
        case .heat: await camera.handle(.pressure(.shutdown))
        case .noSpace:
            outside.freeBytes = SpaceBudget.reserve
            await camera.tick()
        case .failure: await camera.handle(.recordingFailed("disk"))
        }
        #expect(camera.state == .interrupted(cause))
        let closed = try #require(camera.lastClosed)
        #expect(closed.cause == cause && closed.files == 1 && closed.problem == nil && abs(closed.seconds - 1.5) < 0.1)
        #expect(outside.recorded.map(\.kind.format) == [.standard] && store.all.count == 1)
        #expect(store.originals.map(\.state) == [.finished] && store.unsettled.isEmpty)
        #expect(try await pictures(store.movieURL(try #require(store.all.first).id)).count == 45)
        let onDrive = try FileManager.default.contentsOfDirectory(at: drives.folder("T7"), includingPropertiesForKeys: nil)
        #expect(onDrive.count == 1)
        #expect(try await pictures(try #require(onDrive.first)).count == 45)
        #expect(drives.scoped == (1, 1))
    }

    /// `StandardMaker` with the renderer of the app: the file of the regia has
    /// the colours the screen would have had.
    @Test func theStandardMadeAfterHasTheRightColours() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = SIMD3<Float>(0.55, 0.45, 0.4)
        let store = try RecordingStore(root: root)
        let plan = TakePlan(
            format: .log, target: .gallery, now: SaveConditions(usesRegia: true, hasLog: true, hasDrives: false),
            drives: [], mode: .standardAfter)
        let take = Take(
            plan: plan, store: store, drives: drives, settings: CameraSettings(),
            rates: FormatRates(standard: 30_000_000, resolution: .hd1080, fps: 30), now: Date.init, secondStopped: { _ in })
        let recorder = try TakeRecorder(take) { _ in .init(width: 640, height: 360, fps: 30, rotation: 0, audio: nil) }
        #expect(await recorder.opened())
        let original = try logFrame(log)
        for index in 0..<30 {
            while !recorder.isReady { try await Task.sleep(for: .milliseconds(2)) }
            try recorder.append(standard: nil, original: original, at: CMTime(value: CMTimeValue(index), timescale: 30))
        }
        for file in await recorder.finish().phone {
            try store.finish(try #require(UUID(uuidString: file.url.deletingPathExtension().lastPathComponent)))
        }
        let maker = StandardMaker(store: store) { _ in
            let renderer = try LUTRenderer()
            return { try renderer.render($0) }
        }
        let made = try #require(await maker.makeAll().first)
        let all = try await pictures(store.movieURL(made.id))
        #expect(all.count == 30)
        let seen = try color(of: try #require(all.last), x: 320, y: 180)
        let difference = abs(seen - AppleLog.rec709(log)).max() * 255
        #expect(difference <= 5, "\(seen): \(difference)")
    }
}
