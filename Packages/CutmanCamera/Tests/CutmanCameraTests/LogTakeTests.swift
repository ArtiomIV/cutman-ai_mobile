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

    /// Only the 1x has the Log.
    private let driver = FakeDriver(
        CameraCapabilities(
            lenses: CameraCapabilities.twoLenses.lenses.map {
                LensCapability(
                    id: $0.id, zoom: $0.zoom, formats: $0.formats, logFormats: $0.id == "wide" ? $0.formats : [])
            }))

    /// Set to a Log on the drive.
    private func opened(
        _ store: RecordingStore, regia: Bool, _ format: SaveFormat = .log,
        on target: SaveTarget = .drive(id: "T7", name: "Samsung T7")
    ) async throws -> CameraController {
        driver.framesToFilm = 45
        try drives.plug()
        var environment = outside.environment
        environment.drives = drives
        environment.regia = { regia ? .byItself : .notInUse }
        let camera = CameraController(driver: driver, store: store, environment: environment)
        await camera.open(camera: true, microphone: true)
        #expect(await camera.change { $0.saveFormat = format })
        camera.setTarget(target)
        try await until { !camera.storage.drives.isEmpty }
        return camera
    }

    private func until(_ isTrue: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(20)
        while !isTrue(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(isTrue())
    }

    /// For the top bar: its own, next to `minutesLeft` that is of the take.
    @Test func howLongTheDriveLasts() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = try await opened(try RecordingStore(root: root), regia: true)
        let log = try #require(camera.driveMinutesLeft)
        #expect(await camera.change { $0.saveFormat = .standard })
        #expect(try #require(camera.driveMinutesLeft) > log, "a lighter file")
        camera.setTarget(.gallery)
        #expect(camera.driveMinutesLeft == nil)
        camera.setTarget(.drive(id: "T7", name: "Samsung T7"))
        #expect(camera.driveMinutesLeft != nil)
        drives.pull()
        try await until { camera.driveMinutesLeft == nil }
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
        #expect(store.forRegia.isEmpty && store.originals.map(\.kind.format) == [.log] && outside.recorded.isEmpty)
        #expect(camera.lastClosed?.files == 1 && camera.lastClosed?.problem == nil)
        // A Standard on the phone can always be sent by hand, later.
        drives.pull()
        try await until { camera.storage.drive == nil }
        #expect(await camera.change { $0.saveFormat = .standard })
        #expect(camera.copiesToGallery && !camera.galleryCopy)
        await camera.record(rotation: 0)
        await camera.stop()
        #expect(store.forRegia.map(\.gallery) == [.wanted] && outside.recorded.map(\.id) == store.forRegia.map(\.id))
    }

    /// The two rows of the table the simulator cannot write (`CameraStorageTests`).
    @Test(arguments: [true, false]) func proResOnTheDrive(regia: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RecordingStore(root: root)
        let camera = try await opened(store, regia: regia, .logProRes)
        await camera.record(rotation: 0)
        await camera.stop()
        #expect(outside.recorded.map(\.kind.format) == (regia ? [.standard] : []))
        // A loaded Mac may close it after the half second a take waits.
        try await until { store.unsettled.isEmpty }
        #expect(store.originals.map(\.kind.format) == [.logProRes] && store.everything.count == (regia ? 2 : 1))
        #expect(store.everything.allSatisfy { $0.state == .finished })
        let file = try #require(
            try FileManager.default.contentsOfDirectory(at: drives.folder("T7"), includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "MOV" })
        #expect(try await pictures(file).count == 45)
        let track = try #require(try await AVURLAsset(url: file).loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.formatDescriptions).map(\.mediaSubType) == [.proRes422HQ])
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
        #expect(outside.recorded.map(\.kind.format) == [.standard] && store.forRegia.count == 1)
        // A loaded Mac may close it after the half second a take waits.
        try await until { store.unsettled.isEmpty }
        #expect(store.originals.map(\.state) == [.finished])
        #expect(try await pictures(store.movieURL(try #require(store.forRegia.first).id)).count == 45)
        let onDrive = try FileManager.default.contentsOfDirectory(at: drives.folder("T7"), includingPropertiesForKeys: nil)
        #expect(onDrive.count == 1)
        #expect(try await pictures(try #require(onDrive.first)).count == 45)
        #expect(drives.scoped == (1, 1))
    }

    // MARK: - A drive that does not answer

    /// The operator presses «Registra» while the test of the drive hangs: the
    /// take starts, elsewhere, and he knows.
    @Test(arguments: [true, false]) func recordWhileTheSpeedTestHangs(regia: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RecordingStore(root: root)
        let camera = try await opened(store, regia: regia, .logProRes)
        await camera.storage.checkIfNeeded()
        drives.hang()
        await camera.tick()
        try await until { camera.storage.testing == "T7" }
        let tap = ContinuousClock.now
        await camera.record(rotation: 0)
        #expect(tap.duration(to: .now) < .seconds(15), "half a second, and what a loaded Mac adds")
        #expect(camera.state == .recording && camera.recordingSince != nil)
        #expect(camera.storage.busy == ["T7"] && camera.storage.testing == "T7", "still hanging")
        #expect(camera.storage.takeNotice == .driveNotReady(.busy, then: regia ? .regia : .gallery(.log)))
        await camera.stop()
        #expect(outside.recorded.map(\.kind.format) == [regia ? .standard : .log])
        #expect(store.everything.allSatisfy { $0.kind.drive == nil })
        drives.release()
        try await until { camera.storage.busy.isEmpty && camera.storage.testing == nil }
        #expect(camera.nextPlan.second?.isOnDrive == true)
    }

    /// The same while it is not known yet whether the drive can be written.
    @Test(arguments: [true, false]) func recordWhileTheWriteCheckHangs(regia: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RecordingStore(root: root)
        let camera = try await opened(store, regia: regia)
        drives.hang()
        await camera.tick()
        try await until { drives.waiting == 1 }
        #expect(camera.storage.testing == nil, "it is not the speed that is tried")
        await camera.record(rotation: 0)
        #expect(camera.state == .recording && camera.storage.busy == ["T7"])
        #expect(camera.storage.takeNotice == .driveNotReady(.busy, then: regia ? .regia : .gallery(.log)))
        await camera.stop()
        #expect(outside.recorded.map(\.kind.format) == [regia ? .standard : .log])
        drives.release()
        try await until { camera.storage.busy.isEmpty }
        #expect(camera.nextPlan.second?.isOnDrive == true && camera.storage.notWritable.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: drives.folder("T7").path).isEmpty)
    }

    /// Known within a second of plugging it in, and a take goes elsewhere: as
    /// without the drive.
    @Test(arguments: [true, false]) func aDriveThatCannotBeWritten(regia: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RecordingStore(root: root)
        let camera = try await opened(store, regia: regia)
        drives.refusal = POSIXError(.EROFS)
        await camera.tick()
        try await until { !camera.storage.notWritable.isEmpty }
        #expect(camera.driveMinutesLeft == nil, "never «oltre 24 h»")
        #expect(camera.nextPlan.notice == .driveNotReady(.notWritable, then: regia ? .regia : .gallery(.log)))
        await camera.record(rotation: 0)
        #expect(camera.state == .recording && camera.storage.takeNotice == nil, "said before")
        await camera.stop()
        #expect(outside.recorded.map(\.kind.format) == [regia ? .standard : .log])
        #expect(store.everything.allSatisfy { $0.kind.drive == nil })
    }

    /// Nothing is tried on a drive that records or closes a file.
    @Test func noCheckDuringATake() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = try await opened(try RecordingStore(root: root), regia: true)
        await camera.record(rotation: 0)
        await camera.tick()
        await camera.storage.checkIfNeeded()
        #expect(drives.scoped.started == 1, "the file of the take")
        drives.hang(.closing)
        await camera.stop()
        #expect(camera.storage.closingNotice != nil)
        await camera.storage.checkIfNeeded()
        #expect(drives.scoped.started == 1)
        drives.release()
        try await until { camera.storage.closingNotice == nil }
        await camera.storage.checkIfNeeded()
        #expect(drives.scoped == (2, 2))
    }

    /// The QR scanner needs the phone for itself.
    @Test func theSpeedTestStopsForTheScanner() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = try await opened(try RecordingStore(root: root), regia: true, .logProRes)
        await camera.tick()
        // The first is the write check.
        try await until { drives.scoped.started == 2 }
        await camera.close()
        await camera.lend()
        // Not waited for longer than a moment: a slow Mac needs more.
        try await until { camera.storage.testing == nil }
        #expect(drives.scoped.stopped == 2 && camera.storage.busy.isEmpty)
        #expect(camera.storage.speeds.isEmpty, "stopped, not finished")
    }

    /// Nothing is recorded, and nothing says so, until the only file is open.
    @Test func theClockWaitsForTheDrive() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = try await opened(try RecordingStore(root: root), regia: false)
        // On a loaded Mac the usual ones can pass before `release`.
        driver.patience = 60
        drives.hang()
        let recording = Task { await camera.record(rotation: 0) }
        try await until { camera.storage.takeNotice != nil }
        #expect(camera.storage.takeNotice == .openingDrive)
        #expect(camera.state == .opening && camera.recordingSince == nil)
        #expect(camera.refusal(for: CameraSettings()) != nil, "the format must not change under it")
        drives.release()
        await recording.value
        #expect(camera.state == .recording && camera.recordingSince != nil && camera.storage.takeNotice == nil)
        await camera.stop()
        #expect(camera.lastClosed?.files == 1 && camera.lastClosed?.problem == nil)
    }

    @Test func stoppedWhileTheDriveOpens() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RecordingStore(root: root)
        let camera = try await opened(store, regia: false)
        // Only `stop` ends the wait.
        driver.patience = 60
        drives.hang()
        let recording = Task { await camera.record(rotation: 0) }
        try await until { camera.state == .opening && drives.waiting == 1 }
        // The drive never answers: this must.
        let tap = ContinuousClock.now
        await camera.stop()
        await recording.value
        #expect(tap.duration(to: .now) < .seconds(30))
        #expect(camera.state == .ready && camera.startFailed && camera.storage.takeNotice == .driveDidNotOpen)
        drives.release()
        try await until { drives.scoped == (1, 1) && store.unsettled.isEmpty }
        #expect(store.everything.isEmpty && outside.recorded.isEmpty)
    }

    /// The take ends without it; the operator must not pull it out yet.
    @Test(arguments: [true, false]) func theDriveIsStillWriting(regia: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RecordingStore(root: root)
        let camera = try await opened(store, regia: regia)
        await camera.record(rotation: 0)
        drives.hang(.closing)
        await camera.stop()
        #expect(camera.state == .ready && camera.storage.closingNotice == .stillWriting)
        let closed = try #require(camera.lastClosed)
        #expect(closed.files == 1 && closed.problem == nil && abs(closed.seconds - 1.5) < 0.1)
        #expect(store.originals.map(\.state) == [.recording] && outside.recorded.count == (regia ? 1 : 0))
        drives.release()
        try await until { camera.storage.closingNotice == nil }
        #expect(store.originals.map(\.state) == [.finished] && camera.storage.takeNotice == nil)
    }

    /// The Log on the phone is still being closed: nobody judges it, copies it
    /// or throws it away, whatever comes meanwhile.
    @Test func theLogOfThePhoneIsLate() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try RecordingStore(root: root)
        let camera = try await opened(store, regia: true, on: .gallery)
        let latch = Latch()
        driver.lateLog = latch
        await camera.record(rotation: 0)
        await camera.stop()
        #expect(outside.recorded.map(\.kind.format) == [.standard])
        driver.starts = .failsBeforeTheFile
        await camera.record(rotation: 0)
        #expect(camera.startFailed)
        let log = try #require(store.originals.first)
        #expect(log.state == .recording && store.hasMovie(log.id) && camera.storage.closingNotice == nil)
        latch.open()
        try await until { outside.recorded.count == 2 }
        #expect(outside.recorded.last?.id == log.id && store.recording(log.id)?.state == .finished)
    }

    @Test func aLensWithoutLogInTheMiddle() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = try await opened(try RecordingStore(root: root), regia: true)
        await camera.record(rotation: 0)
        #expect(!camera.canSelect(lens: "tele"))
        #expect(await camera.select(lens: "tele") == false)
        #expect(camera.lensID == "wide" && camera.refusal?.text.contains("non ha il Log a 30 fps") == true)
        await camera.stop()
        #expect(await camera.select(lens: "tele") && camera.refusal == nil)
        // A Standard: any lens with that rate.
        #expect(await camera.select(lens: "wide"))
        #expect(await camera.change { $0.saveFormat = .standard })
        await camera.record(rotation: 0)
        #expect(await camera.select(lens: "tele"))
        await camera.stop()
    }

    /// `StandardMaker` with the renderer of the app: the file of the regia has
    /// the colours the screen would have had.
    @Test func theStandardMadeAfterHasTheRightColours() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let log = SIMD3<Float>(0.55, 0.45, 0.4)
        let store = try RecordingStore(root: root)
        let plan = TakePlan(
            format: .log, target: .gallery, now: SaveConditions(regia: .byItself, hasLog: true, hasDrives: false),
            drives: [], mode: .standardAfter)
        let take = Take(
            plan: plan, store: store, drives: drives, settings: CameraSettings(),
            rates: FormatRates(nominal: 30_000_000, resolution: .hd1080, fps: 30), now: Date.init, secondStopped: { _ in })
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
