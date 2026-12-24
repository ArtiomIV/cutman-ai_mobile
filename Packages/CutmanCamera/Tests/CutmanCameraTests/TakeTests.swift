import AVFoundation
import Foundation
import Testing

@testable import CutmanCamera

/// What a second file told, from its own thread.
private final class Told: @unchecked Sendable {
    // @unchecked: touched only under `lock`.
    private let lock = NSLock()
    private var list: [SecondFile.Stop] = []
    private var count = 0
    var stops: [SecondFile.Stop] { lock.withLock { list } }
    func add(_ stop: SecondFile.Stop) { lock.withLock { list.append(stop) } }
    /// How many times it was said that the regia gets no pictures.
    var standardMissing: Int { lock.withLock { count } }
    func addMissing() { lock.withLock { count += 1 } }
}

/// A take on real encoders, small and faster than real time, on a drive made
/// of a folder.
private struct Stage {
    static let fps = 30
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("take-\(UUID().uuidString)")
    let store: RecordingStore
    let drives = FakeDrives()
    let told = Told()
    private let standard: CVPixelBuffer
    private let original: CVPixelBuffer

    /// - Parameter noise: a Log as heavy as it can be.
    init(noise: Bool = false) throws {
        store = try RecordingStore(root: root)
        try drives.plug()
        standard = try frame([0.5, 0.5, 0.5])
        original = try logFrame([0.49, 0.49, 0.49])
        if noise {
            CVPixelBufferLockBaseAddress(original, [])
            defer { CVPixelBufferUnlockBaseAddress(original, []) }
            let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(original, 0)).assumingMemoryBound(to: UInt16.self)
            let count = CVPixelBufferGetBytesPerRowOfPlane(original, 0) * CVPixelBufferGetHeightOfPlane(original, 0) / 2
            for i in 0..<count { luma[i] = UInt16.random(in: 64...940) << 6 }
        }
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func recorder(
        _ format: SaveFormat, on target: SaveTarget = .drive(id: "T7", name: "Samsung T7"), usesRegia: Bool = true,
        mode: TakePlan.Mode = .together
    ) throws -> TakeRecorder {
        let plan = TakePlan(
            format: format, target: target, now: SaveConditions(regia: usesRegia ? .byItself : .notInUse, hasLog: true, hasDrives: true),
            drives: drives.drives, mode: mode)
        let rates = FormatRates(nominal: 30_000_000, resolution: .hd1080, fps: Self.fps)
        let told = told
        let take = Take(
            plan: plan, store: store, drives: drives, settings: CameraSettings(), rates: rates, now: Date.init,
            secondStopped: { told.add($0) }, standardMissing: { told.addMissing() })
        return try TakeRecorder(take) { _ in
            MovieWriter.Format(
                width: 640, height: 360, fps: Self.fps, rotation: 0,
                audio: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1])
        }
    }

    /// - Parameters:
    ///   - waits: for the encoders; the camera does not.
    ///   - converts: false = the Log cannot be made a Standard.
    func record(
        _ frames: Range<Int>, _ recorder: TakeRecorder, waits: Bool = true, converts: Bool = true
    ) async throws {
        for index in frames {
            let deadline = Date().addingTimeInterval(20)
            while waits, !recorder.isReady, Date() < deadline { try await Task.sleep(for: .milliseconds(2)) }
            let seconds = Double(index) / Double(Self.fps)
            try recorder.append(
                standard: converts ? standard : nil, original: original,
                at: CMTime(value: CMTimeValue(index), timescale: 30))
            try recorder.append(audio: try sound(at: seconds, samples: 48_000 / Self.fps))
        }
    }

    /// As `CameraController` does with the files on the phone.
    func settle(_ outcome: TakeRecorder.Outcome) throws {
        for file in outcome.phone {
            guard case .success = file.result else { continue }
            try store.finish(try #require(UUID(uuidString: file.url.deletingPathExtension().lastPathComponent)))
        }
    }

    func onDrive() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: drives.folder("T7"), includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

private func seconds(_ url: URL) async -> Double { await RecordingStore.playableSeconds(url) ?? 0 }

/// Every frame can be decoded: more than «it has a length».
private func decoded(_ url: URL) async throws -> Int {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
        track: track,
        outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange])
    reader.add(output)
    reader.startReading()
    var frames = 0
    while let sample = output.copyNextSampleBuffer() { frames += CMSampleBufferGetImageBuffer(sample) == nil ? 0 : 1 }
    #expect(reader.status == .completed)
    return frames
}

private func until(_ seconds: Double = 8, _ isTrue: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !isTrue(), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    #expect(isTrue())
}

@Suite(.serialized, .timeLimit(.minutes(3))) struct TakeTests {
    // MARK: - Two good files

    @Test(arguments: SaveFormat.allCases) func theRegiaAndTheDrive(format: SaveFormat) async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(format)
        #expect(await recorder.opened())
        try await stage.record(0..<45, recorder)
        let outcome = await recorder.finish()
        try stage.settle(outcome)

        let regia = try #require(stage.store.forRegia.first)
        let kept = try #require(stage.store.originals.first)
        #expect(stage.store.forRegia.count == 1 && stage.store.originals.count == 1)
        #expect(regia.kind.format == .standard && regia.state == .finished && regia.gallery == .off)
        #expect(kept.kind.format == format && kept.state == .finished && kept.kind.take == regia.kind.take)
        #expect(kept.kind.drive?.driveName == "Samsung T7" && kept.gallery == .off)
        let files = try stage.onDrive()
        #expect(files.map(\.lastPathComponent) == ["IMG_0001.MOV"] && kept.kind.drive?.fileName == "IMG_0001.MOV")
        #expect(try await decoded(stage.store.movieURL(regia.id)) == 45)
        #expect(try await decoded(files[0]) == 45)
        #expect(try await AVURLAsset(url: files[0]).loadTracks(withMediaType: .audio).count == 1)
        #expect(stage.drives.scoped == (1, 1))
        #expect(stage.told.stops.isEmpty && recorder.dropped == 0)
        // Nothing on the drive is ever deleted, nor on the way to the regia.
        #expect(!stage.store.freeIfSafe(kept.id) && !stage.store.freeIfInGallery(kept.id))
    }

    @Test func aLogForTheGallery() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(.log, on: .gallery)
        try await stage.record(0..<30, recorder)
        let outcome = await recorder.finish()
        #expect(outcome.phone.count == 2)
        try stage.settle(outcome)
        let log = try #require(stage.store.originals.first)
        #expect(log.gallery == .wanted && log.originalName.hasSuffix("_LOG.MOV"))
        #expect(try await decoded(stage.store.movieURL(log.id)) == 30)
        #expect(stage.store.forRegia.count == 1 && stage.drives.scoped == (0, 0))
    }

    /// What the file says of its colours is what a grading program reads.
    @Test(arguments: SaveFormat.allCases) func theColoursWrittenInTheFile(format: SaveFormat) async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(format, usesRegia: false)
        #expect(await recorder.opened())
        try await stage.record(0..<10, recorder)
        _ = await recorder.finish()
        #expect(stage.store.forRegia.isEmpty, "without the regia there is one file")
        let track = try #require(
            try await AVURLAsset(url: try stage.onDrive()[0]).loadTracks(withMediaType: .video).first)
        let description = try #require(try await track.load(.formatDescriptions).first)
        let codec = CMFormatDescriptionGetMediaSubType(description)
        let tags = CMFormatDescriptionGetExtensions(description) as? [String: Any] ?? [:]
        let primaries = tags[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String
        let transfer = tags[kCMFormatDescriptionExtension_TransferFunction as String] as? String
        guard format.isLog else {
            #expect(codec == kCMVideoCodecType_HEVC)
            #expect(primaries == kCMFormatDescriptionColorPrimaries_ITU_R_709_2 as String)
            #expect(transfer == kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
            return
        }
        #expect(codec == (format == .log ? kCMVideoCodecType_HEVC : kCMVideoCodecType_AppleProRes422HQ))
        #expect(primaries == kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)
        #expect(transfer == nil, "Log is not a curve to show it with")
        if #available(macOS 14.2, iOS 17.2, *) {
            #expect(
                tags[kCMFormatDescriptionExtension_LogTransferFunction as String] as? String
                    == kCMFormatDescriptionLogTransferFunction_AppleLog as String)
        }
    }

    // MARK: - T16.27.C: how a take can end

    /// How a call, the heat and the space of the phone end it: `finish` at any
    /// moment. Who calls it, and the words, are `CameraController`'s.
    @Test func theTakeIsCutShort() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(.log)
        // Without waiting for the drive to be open.
        try await stage.record(0..<20, recorder)
        let outcome = await recorder.finish()
        try stage.settle(outcome)
        #expect(try await decoded(stage.store.movieURL(try #require(stage.store.forRegia.first).id)) == 20)
        #expect(try await decoded(try #require(try stage.onDrive().first)) == 20)
        #expect(stage.drives.scoped == (1, 1) && stage.told.stops.isEmpty)
    }

    @Test func theDriveIsPulledOut() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(.log)
        try await stage.record(0..<60, recorder)
        stage.drives.pull()
        try await until { !stage.told.stops.isEmpty }
        // The regia's goes on.
        try await stage.record(60..<90, recorder)
        try stage.settle(await recorder.finish())
        #expect(stage.told.stops.map(\.cause) == [.disconnected])
        #expect(try await decoded(stage.store.movieURL(try #require(stage.store.forRegia.first).id)) == 90)
        #expect(stage.drives.scoped == (1, 1))
    }

    @Test func theDriveIsFull() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(.log)
        try await stage.record(0..<60, recorder)
        try stage.drives.plug(free: ExternalDrive.reserve)
        try await until { !stage.told.stops.isEmpty }
        try await stage.record(60..<75, recorder)
        try stage.settle(await recorder.finish())
        #expect(stage.told.stops.map(\.cause) == [.full])
        let kept = try #require(stage.told.stops.first).seconds
        // The last frames may still have been waiting for the encoder.
        let frames = Int((kept * 30).rounded()) + 1
        #expect((60 - SecondFile.maxHeld...60).contains(frames), "\(kept)")
        #expect(try await decoded(try stage.onDrive()[0]) == frames, "the reserve leaves room to close it")
        #expect(try await decoded(stage.store.movieURL(try #require(stage.store.forRegia.first).id)) == 75)
        #expect(stage.store.originals.first?.state == .finished && stage.drives.scoped == (1, 1))
    }

    /// Faster than the encoders: what is not in a file is counted as lost.
    @Test(arguments: [true, false]) func everyFrameIsCounted(onDrive: Bool) async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(.log, on: onDrive ? .drive(id: "T7", name: "Samsung T7") : .gallery)
        var given = 0
        while recorder.dropped == 0, given < 2000 {
            try await stage.record(given..<(given + 1), recorder, waits: false)
            given += 1
        }
        let outcome = await recorder.finish()
        let main = try #require(outcome.phone.first).result.get()
        let second = try #require(onDrive ? outcome.drive.first : outcome.phone.last).result.get()
        #expect(main.dropped > 0 && main.frames + main.dropped == given, "\(main)")
        #expect(second.frames + outcome.dropped + recorder.skipped == given, "\(second), \(outcome.dropped)")
        #expect(try await decoded(main.url) == main.frames)
        #expect(try await decoded(second.url) == second.frames)
        #expect(stage.told.stops.isEmpty)
    }

    /// A Log alone on the phone goes on, as a Standard does.
    @Test func theOnlyFileOfThePhoneLosesFrames() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(.log, on: .gallery, usesRegia: false)
        var given = 0
        // More than would end a file on a drive.
        while recorder.dropped < 40, given < 5000 {
            try await stage.record(given..<(given + 1), recorder, waits: false)
            given += 1
        }
        let outcome = await recorder.finish()
        let log = try #require(outcome.phone.first).result.get()
        #expect(outcome.dropped >= 40 && stage.told.stops.isEmpty)
        #expect(log.frames + outcome.dropped + recorder.skipped == given)
    }

    /// Said after a second of them, and once.
    @Test func framesThatCannotBeConverted() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(.log)
        try await stage.record(0..<29, recorder, converts: false)
        try await stage.record(29..<30, recorder)
        try await stage.record(30..<59, recorder, converts: false)
        #expect(stage.told.standardMissing == 0)
        try await stage.record(59..<120, recorder, converts: false)
        #expect(stage.told.standardMissing == 1)
        let outcome = await recorder.finish()
        #expect(try outcome.drive.first?.result.get().frames == 120, "the Log does not need it")
    }

    /// Its own word: neither «no video», nor a file to judge.
    @Test func theDriveIsSlowToClose() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(.log, usesRegia: false)
        #expect(await recorder.opened())
        try await stage.record(0..<45, recorder)
        stage.drives.hang(.closing)
        let outcome = await recorder.finish()
        let late = try #require(outcome.late)
        #expect(outcome.drive.isEmpty && outcome.stopped == nil && abs(late.seconds - 44.0 / 30) < 0.1)
        #expect(stage.store.originals.map(\.state) == [.recording])
        stage.drives.release()
        #expect(await late.end.value.drive.count == 1)
        #expect(stage.store.originals.map(\.state) == [.finished] && stage.store.unsettled.isEmpty)
    }

    /// The drive takes nothing: few frames are held, and the regia loses none.
    @Test func theDriveIsTooSlow() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        stage.drives.hang()
        let recorder = try stage.recorder(.log)
        // Its first frames alone: those of the regia must be waited for.
        for index in 0..<120 {
            let deadline = Date().addingTimeInterval(20)
            while recorder.isMainBusy, Date() < deadline { try await Task.sleep(for: .milliseconds(2)) }
            try await stage.record(index..<(index + 1), recorder, waits: false)
        }
        #expect(stage.told.stops.map(\.cause) == [.tooSlow])
        stage.drives.release()
        let outcome = await recorder.finish()
        try stage.settle(outcome)
        #expect(try await decoded(stage.store.movieURL(try #require(stage.store.forRegia.first).id)) == 120)
        #expect(stage.store.originals.isEmpty, "nothing was written: no trace")
        #expect(stage.drives.scoped.started == stage.drives.scoped.stopped)
    }

    /// A drive that never answers does not hold the end of the take.
    @Test func theDriveHangs() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        stage.drives.hang()
        let recorder = try stage.recorder(.log)
        try await stage.record(0..<5, recorder, waits: false)
        let started = Date()
        let outcome = await recorder.finish()
        #expect(Date().timeIntervalSince(started) < 3)
        #expect(outcome.late != nil && outcome.drive.isEmpty && outcome.phone.count == 1)
        stage.drives.release()
        _ = await outcome.late?.end.value
        #expect(stage.drives.scoped == (1, 1) && stage.store.originals.isEmpty, "not one frame: no trace")
    }

    /// Without the regia the drive's file is the only one: the take ends.
    @Test func theOnlyFileStops() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(.log, usesRegia: false)
        #expect(await recorder.opened())
        try await stage.record(0..<30, recorder)
        stage.drives.pull()
        try await until { !stage.told.stops.isEmpty }
        await #expect(throws: TakeRecorder.Failure.onlyFileStopped(.disconnected)) {
            try await stage.record(30..<31, recorder)
        }
        let outcome = await recorder.finish()
        #expect(outcome.phone.isEmpty && outcome.drive.count == 1)
        #expect(stage.drives.scoped == (1, 1))
    }

    @Test func aDriveThatDoesNotOpen() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let alone = try stage.recorder(.log, usesRegia: false)
        _ = await alone.finish()
        let recorder = try stage.recorder(.log, usesRegia: false)
        #expect(await recorder.opened())
        stage.drives.access = .denied
        let refused = try stage.recorder(.log, usesRegia: false)
        #expect(!(await refused.opened()))
        _ = await recorder.finish()
        #expect(await refused.finish().drive.isEmpty)
        #expect(stage.store.originals.isEmpty, "nothing recorded, no trace")
        #expect(stage.drives.scoped.started == stage.drives.scoped.stopped)
    }

    /// The bytes as they are on disk in the middle of the take, as after the
    /// app was killed.
    @Test func theAppIsKilled() async throws {
        let stage = try Stage()
        let later = stage.root.deletingLastPathComponent().appendingPathComponent("later-\(UUID().uuidString)")
        defer {
            stage.remove()
            try? FileManager.default.removeItem(at: later)
        }
        let recorder = try stage.recorder(.log)
        // More than one fragment of the drive.
        try await stage.record(0..<400, recorder)
        try await until { stage.store.originals.first?.kind.drive?.bookmark != nil }
        try await Task.sleep(for: .seconds(1))
        try FileManager.default.copyItem(at: stage.root, to: later)

        let store = try RecordingStore(root: later)
        #expect(await store.recover().map(\.kind.format) == [.standard], "the launch does not wait for a drive")
        #expect(await store.recoverFromDrives().map(\.kind.format) == [.log])
        let regia = try #require(store.forRegia.first)
        #expect(store.forRegia.count == 1 && regia.state == .finished)
        #expect(await seconds(store.movieURL(regia.id)) >= 400.0 / 30 - 2 * MovieWriter.fragmentSeconds)
        #expect(store.originals.map(\.state) == [.finished])
        #expect(await seconds(try stage.onDrive()[0]) >= MovieWriter.driveFragmentSeconds - 1)
        _ = await recorder.finish()
    }

    // MARK: - The Standard after the stop

    private func recordedAlone(_ stage: Stage, on target: SaveTarget, frames: Int = 60) async throws {
        let recorder = try stage.recorder(.log, on: target, mode: .standardAfter)
        #expect(await recorder.opened())
        try await stage.record(0..<frames, recorder)
        try await until { target == .gallery || stage.store.originals.first?.kind.drive?.bookmark != nil }
        let outcome = await recorder.finish()
        try stage.settle(outcome)
        let file = try #require((outcome.phone + outcome.drive).first).result.get()
        #expect(file.frames == frames && file.dropped == 0, "\(file), \(recorder.dropped), \(stage.told.stops)")
        #expect(try await decoded(file.url) == frames)
        #expect(stage.store.forRegia.isEmpty && stage.store.owingStandard.count == 1)
    }

    private func leftovers(_ stage: Stage) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: stage.root.path).filter { $0.hasSuffix(".making") }
    }

    @Test(arguments: [true, false]) func theStandardIsMadeFromTheLog(onDrive: Bool) async throws {
        let stage = try Stage()
        defer { stage.remove() }
        try await recordedAlone(stage, on: onDrive ? .drive(id: "T7", name: "Samsung T7") : .gallery)
        let log = try #require(stage.store.owingStandard.first)
        // Of a time it was cut.
        try Data([1, 2, 3]).write(to: stage.store.unfinishedStandard(log.id, 0))
        let progress = Told()
        let maker = StandardMaker(store: stage.store) { _ in { _ in try frame([0.5, 0.5, 0.5]) } }
        let made = await maker.makeAll { progress.add(.init(cause: .failed, seconds: $0.fraction)) }
        let standard = try #require(made.first)
        #expect(made.count == 1 && stage.store.forRegia == made && standard.kind.isForRegia && standard.gallery == .off)
        #expect(standard.startedAt == log.startedAt && standard.kind.take == log.kind.take)
        let file = stage.store.movieURL(standard.id)
        #expect(try await decoded(file) == 60)
        #expect(try await AVURLAsset(url: file).loadTracks(withMediaType: .audio).count == 1)
        #expect(progress.stops.map(\.seconds) == progress.stops.map(\.seconds).sorted() && !progress.stops.isEmpty)
        #expect(stage.store.owingStandard.isEmpty)
        #expect(try leftovers(stage).isEmpty)
        #expect(await maker.makeAll().isEmpty, "once")
    }

    @Test func makingItIsCancelledAndDoneLater() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        try await recordedAlone(stage, on: .gallery)
        let count = Told()
        let cancelled = StandardMaker(store: stage.store) { _ in
            { _ in
                count.add(.init(cause: .failed, seconds: 0))
                if count.stops.count == 20 { withUnsafeCurrentTask { $0?.cancel() } }
                return try frame([0.5, 0.5, 0.5])
            }
        }
        #expect(await Task { await cancelled.makeAll() }.value.isEmpty)
        #expect(count.stops.count == 20)
        #expect(try leftovers(stage).isEmpty)
        #expect(stage.store.forRegia.isEmpty && stage.store.owingStandard.count == 1)
        let maker = StandardMaker(store: stage.store) { _ in { _ in try frame([0.5, 0.5, 0.5]) } }
        #expect(await maker.makeAll().count == 1)
    }

    @Test func theLogIsNotThere() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        try await recordedAlone(stage, on: .drive(id: "T7", name: "Samsung T7"), frames: 10)
        try FileManager.default.removeItem(at: try stage.onDrive()[0])
        let maker = StandardMaker(store: stage.store) { _ in { $0 } }
        #expect(await maker.makeAll().isEmpty)
        #expect(stage.store.owingStandard.count == 1, "asked again when the drive is back")
    }
}

#if os(macOS)
    /// A real exFAT volume, like that of a camera drive: a file that is a disk.
    private struct Disk {
        let image = FileManager.default.temporaryDirectory.appendingPathComponent("exfat-\(UUID().uuidString).dmg")
        var volume: URL { image.deletingPathExtension() }

        init(megabytes: Int) throws {
            try run(["create", "-size", "\(megabytes)m", "-fs", "ExFAT", "-volname", "T7", "-layout", "NONE", image.path])
            try attach()
        }

        func attach() throws { try run(["attach", image.path, "-mountpoint", volume.path, "-nobrowse"]) }
        func detach() throws { try run(["detach", volume.path, "-force"]) }

        func remove() {
            try? detach()
            try? FileManager.default.removeItem(at: image)
            try? FileManager.default.removeItem(at: volume)
        }

        private func run(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    /// Only when asked: `REAL_VOLUME=1 swift test --filter RealVolumeTests`.
    @Suite(
        .serialized, .timeLimit(.minutes(4)), .enabled(if: ProcessInfo.processInfo.environment["REAL_VOLUME"] != nil))
    struct RealVolumeTests {
        /// The volume disappears under the encoder, before iOS says it.
        @Test func pulledOut() async throws {
            let (stage, disk) = (try Stage(), try Disk(megabytes: 200))
            defer {
                stage.remove()
                disk.remove()
            }
            try stage.drives.plug(folder: disk.volume)
            let recorder = try stage.recorder(.log)
            try await stage.record(0..<450, recorder)
            // The next push down to the drive.
            try await Task.sleep(for: .seconds(MovieWriter.driveFragmentSeconds + 1.5))
            try disk.detach()
            stage.drives.pull()
            try await stage.record(450..<600, recorder)
            let started = Date()
            let outcome = await recorder.finish()
            #expect(Date().timeIntervalSince(started) < SecondFile.patience + 3)
            try stage.settle(outcome)
            #expect(stage.told.stops.map(\.cause) == [.disconnected])
            #expect(try await decoded(stage.store.movieURL(try #require(stage.store.forRegia.first).id)) == 600)
            try disk.attach()
            let left = try await decoded(try #require(try stage.onDrive().first { $0.pathExtension == "MOV" }))
            let promised = try #require(stage.told.stops.first).seconds
            #expect(promised > 3 && Double(left) / 30 >= promised, "\(left) frames, said \(promised) s")
            #expect(stage.drives.scoped == (1, 1))
        }

        /// iOS has not said that it is full: the write fails.
        @Test func full() async throws {
            let (stage, disk) = (try Stage(noise: true), try Disk(megabytes: 120))
            defer {
                stage.remove()
                disk.remove()
            }
            try stage.drives.plug(folder: disk.volume)
            let recorder = try stage.recorder(.logProRes)
            var frames = 0
            while stage.told.stops.isEmpty, frames < 3000 {
                try await stage.record(frames..<(frames + 30), recorder)
                frames += 30
            }
            try stage.settle(await recorder.finish())
            #expect(stage.told.stops.map(\.cause) == [.full])
            #expect(try await decoded(stage.store.movieURL(try #require(stage.store.forRegia.first).id)) == frames)
            let left = try await decoded(try #require(try stage.onDrive().first { $0.pathExtension == "MOV" }))
            #expect(left >= 270, "\(left) of \(frames)")
        }
    }
#endif

struct LossesTests {
    @Test func aFewNowAndThenAreAllowed() {
        var losses = Losses()
        #expect(!(0..<200).contains { losses.add(at: Double($0), limit: 30) })
        var burst = Losses()
        let answers = (0..<30).map { burst.add(at: 100 + Double($0) / 30, limit: 30) }
        #expect(answers.firstIndex(of: true) == 29)
    }

    /// The encoder pauses: what it did not take is offered again.
    @Test func heldFramesAreGivenLater() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("held-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try MovieWriter(url: url, format: .init(width: 640, height: 360, fps: 30, rotation: 0))
        let picture = try frame([0.5, 0.5, 0.5])
        writer.paused = true
        for index in 0..<3 { try writer.append(picture, at: CMTime(value: CMTimeValue(index), timescale: 30)) }
        #expect(writer.held == 3)
        writer.paused = false
        for _ in 0..<500 where writer.held > 0 {
            try writer.retry()
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(writer.held == 0)
        #expect(try await writer.finish().frames == 3)
    }
}
