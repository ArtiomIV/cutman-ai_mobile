import AVFoundation
import Foundation
import Testing

@testable import CutmanCamera

/// «Proporzioni»: which part of the frame, how it is turned, what is seen.
struct VideoShapeTests {
    @Test func whatIsKept() {
        func crop(_ shape: VideoShape, _ size: VideoResolution, _ rotation: Int) -> FrameCrop? {
            shape.crop(width: size.width, height: size.height, rotation: rotation)
        }
        #expect(crop(.fourFive, .uhd4K, 90) == FrameCrop(x: 570, width: 2700, height: 2160))
        #expect(crop(.fourFive, .uhd4K, 270) == crop(.fourFive, .uhd4K, 90))
        #expect(crop(.fourFive, .uhd4K, 0) == FrameCrop(x: 1056, width: 1728, height: 2160))
        #expect(crop(.fourFive, .uhd4K, 180) == crop(.fourFive, .uhd4K, 0))
        #expect(crop(.square, .uhd4K, 0) == FrameCrop(x: 840, width: 2160, height: 2160))
        // The middle would be column 285: one of colour is two pixels wide.
        #expect(crop(.fourFive, .hd1080, 90) == FrameCrop(x: 284, width: 1350, height: 1080))
        #expect(crop(.fourFive, .hd1080, 0) == FrameCrop(x: 528, width: 864, height: 1080))
        #expect(crop(.square, .hd1080, 90) == FrameCrop(x: 420, width: 1080, height: 1080))
        for shape in [VideoShape.auto, .tall, .wide] {
            #expect(crop(shape, .uhd4K, 0) == nil && crop(shape, .uhd4K, 90) == nil)
            #expect(shape.part(rotation: 90) == PreviewGeometry.whole)
        }
    }

    /// The shape asked is the one written, however the phone is held.
    @Test func theTurnOfTheFile() {
        for shape in [VideoShape.auto, .fourFive, .square] {
            #expect(shape.rotation(held: 180, screen: 90) == 180 && shape.rotation(held: nil, screen: 90) == 90)
        }
        #expect(VideoShape.wide.rotation(held: 180, screen: 0) == 180)
        #expect(VideoShape.wide.rotation(held: 90, screen: 180) == 180, "still upright: as the screen")
        #expect(VideoShape.wide.rotation(held: 90, screen: 90) == 0, "the screen has not turned yet")
        #expect(VideoShape.wide.rotation(held: nil, screen: 180) == 180)
        #expect(VideoShape.tall.rotation(held: 0, screen: 90) == 90)
        #expect(VideoShape.tall.rotation(held: 0, screen: 0) == 90)
        #expect(VideoShape.tall.rotation(held: 270, screen: 90) == 270)
    }

    @Test func savedSettings() throws {
        func read(_ json: String) throws -> CameraSettings {
            try JSONDecoder().decode(CameraSettings.self, from: Data(json.utf8))
        }
        #expect(try read(#"{"wantedFPS": 25}"#).shape == .auto, "of an older version")
        let newer = try read(#"{"wantedFPS": 25, "shape": "21:9"}"#)
        #expect(newer.shape == .auto && newer.wantedFPS == 25)
        for shape in VideoShape.allCases {
            var settings = CameraSettings()
            settings.shape = shape
            #expect(try JSONDecoder().decode(CameraSettings.self, from: JSONEncoder().encode(settings)) == settings)
        }
    }

    /// The numbers of the sketch: 103 and 151 points of black over and under a
    /// picture of 390 x 693.
    @Test(arguments: [(VideoShape.fourFive, 103.0), (.square, 151.7)]) func whatIsSeenUpright(
        shape: VideoShape, black: Double
    ) throws {
        let shown = PreviewGeometry(
            frame: CGSize(width: 3840, height: 2160), view: CGSize(width: 390, height: 390 * 16.0 / 9), rotation: 90,
            part: shape.part(rotation: 90))
        #expect(shown.videoRect.width == 390 && abs(shown.videoRect.minY - black) < 0.5)
        #expect(abs(shown.frameRect.minY) < 0.001 && abs(shown.frameRect.height - 390 * 16.0 / 9) < 0.001)
        #expect(shown.sensorPoint(at: CGPoint(x: 195, y: black - 2)) == nil, "not in the file")
        #expect(shown.sensorPoint(at: CGPoint(x: 195, y: shown.videoRect.maxY + 2)) == nil)
        let middle = try #require(shown.sensorPoint(at: CGPoint(x: 195, y: shown.videoRect.midY)))
        #expect(abs(middle.x - 0.5) < 1e-9 && abs(middle.y - 0.5) < 1e-9)
    }

    /// A point of the file is where the finger found it: for every turn, the
    /// way of `MovieWriter` from a pixel that was kept.
    @Test(arguments: [VideoShape.fourFive, .square], [0, 90, 180, 270]) func theCornersMatchTheFile(
        shape: VideoShape, rotation: Int
    ) throws {
        let crop = try #require(shape.crop(width: 3840, height: 2160, rotation: rotation))
        let isTurned = rotation % 180 == 90
        let view = CGSize(
            width: isTurned ? crop.height : crop.width, height: isTurned ? crop.width : crop.height)
        let shown = PreviewGeometry(
            frame: CGSize(width: 3840, height: 2160), view: view, rotation: rotation,
            part: shape.part(rotation: rotation))
        #expect(abs(shown.videoRect.width - view.width) < 1e-6 && abs(shown.videoRect.height - view.height) < 1e-6)
        let file = MovieWriter.transform(rotation: rotation, width: crop.width, height: crop.height)
        for (x, y) in [(1, 1), (crop.width - 1, 1), (1, crop.height - 1), (crop.width / 4, crop.height / 2)] {
            let found = try #require(shown.sensorPoint(at: CGPoint(x: x, y: y).applying(file)))
            #expect(abs(found.x * 3840 - Double(crop.x + x)) < 1e-6 && abs(found.y * 2160 - Double(y)) < 1e-6)
        }
    }

    /// The advice is for the whole frame; what the operator asked stays.
    @Test func theAdvisedRate() {
        let whole = MovieWriter.Format(
            width: 3840, height: 2160, fps: 30, rotation: 90,
            video: [AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 48_000_000, AVVideoMaxKeyFrameIntervalKey: 30]])
        func compression(_ format: MovieWriter.Format) -> [String: Any]? {
            format.videoSettings[AVVideoCompressionPropertiesKey] as? [String: Any]
        }
        let cut = whole.cut(to: whole.crop(.square))
        #expect(cut.videoSettings[AVVideoWidthKey] as? Int == 2160 && cut.videoSettings[AVVideoHeightKey] as? Int == 2160)
        #expect(compression(cut)?[AVVideoAverageBitRateKey] as? Int == 27_000_000)
        #expect(compression(cut)?[AVVideoMaxKeyFrameIntervalKey] as? Int == 30)
        #expect(compression(whole.cut(to: whole.crop(.wide)))?[AVVideoAverageBitRateKey] as? Int == 48_000_000)
        var asked = cut
        asked.content = FileFormat(.hevc, .rec709, megabits: 60)
        #expect(compression(asked)?[AVVideoAverageBitRateKey] as? Int == 60_000_000)
    }

    @Test func theRates() {
        let half = FormatRates(nominal: 200_000_000, resolution: .uhd4K, fps: 30, share: 0.5)
        let whole = FormatRates(nominal: 200_000_000, resolution: .uhd4K, fps: 30)
        #expect(half[.standard] == 100_000_000 && half[.log] == 200_000_000)
        #expect(abs(half[.logProRes] - whole[.logProRes] / 2) <= 1)
        let asked = FileFormat(.hevc, .rec709, megabits: 60)
        #expect(half[asked] == whole[asked], "so many bits a second, whatever the shape")
    }
}

/// The pixels that reach the encoders.
@Suite(.serialized, .timeLimit(.minutes(4))) struct VideoShapeFilesTests {
    private static let shades: [Float] = [0.2, 0.4, 0.6, 0.8]

    /// Grey: a shade for each quarter of what is kept, almost white where
    /// nothing is.
    private func paint(_ buffer: CVPixelBuffer, _ part: FrameCrop) throws {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let isDeep = CameraCurve.isTenBit(buffer)
        for y in 0..<part.height {
            for x in 0..<CVPixelBufferGetWidth(buffer) {
                let inside = x - part.x
                let shade =
                    inside < 0 || inside >= part.width
                    ? 0.95 : Self.shades[(y < part.height / 2 ? 0 : 2) + (inside < part.width / 2 ? 0 : 1)]
                let line = base + y * row
                if isDeep {
                    line.assumingMemoryBound(to: UInt16.self)[x] = UInt16((shade * 876 + 64).rounded()) << 6
                } else {
                    line.assumingMemoryBound(to: UInt8.self)[x] = UInt8((shade * 219 + 16).rounded())
                }
            }
        }
    }

    private struct Seen {
        var width = 0
        var height = 0
        /// Just inside each corner.
        var corners: [Float] = []
        var transform = CGAffineTransform.identity
        var tags: [String: Any] = [:]
        var frames = 0
    }

    private func read(_ url: URL, isDeep: Bool) async throws -> Seen {
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        var seen = Seen()
        let (transform, formats) = try await track.load(.preferredTransform, .formatDescriptions)
        seen.transform = transform
        seen.tags = CMFormatDescriptionGetExtensions(try #require(formats.first)) as? [String: Any] ?? [:]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: isDeep
                    ? kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ])
        reader.add(output)
        reader.startReading()
        while let sample = output.copyNextSampleBuffer() {
            guard let picture = CMSampleBufferGetImageBuffer(sample) else { continue }
            seen.frames += 1
            guard seen.frames == 1 else { continue }
            (seen.width, seen.height) = (CVPixelBufferGetWidth(picture), CVPixelBufferGetHeight(picture))
            CVPixelBufferLockBaseAddress(picture, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(picture, 0))
            let row = CVPixelBufferGetBytesPerRowOfPlane(picture, 0)
            for (x, y) in [(3, 3), (seen.width - 4, 3), (3, seen.height - 4), (seen.width - 4, seen.height - 4)] {
                let line = base + y * row
                seen.corners.append(
                    isDeep
                        ? (Float(line.assumingMemoryBound(to: UInt16.self)[x] >> 6) - 64) / 876
                        : (Float(line.assumingMemoryBound(to: UInt8.self)[x]) - 16) / 219)
            }
        }
        #expect(reader.status == .completed)
        return seen
    }

    private func check(_ seen: Seen, _ part: FrameCrop, rotation: Int, _ name: String) {
        #expect(seen.width == part.width && seen.height == part.height, "\(name)")
        #expect(
            seen.transform == MovieWriter.transform(rotation: rotation, width: part.width, height: part.height), "\(name)")
        #expect(seen.frames == 10, "\(name)")
        #expect(seen.corners.count == 4)
        for (found, wanted) in zip(seen.corners, Self.shades) {
            #expect(abs(found - wanted) < 0.05, "\(name): \(seen.corners)")
        }
    }

    private static let second: [FileFormat] = [
        .log, .hdr, .h264, .logProRes, FileFormat(.proRes(.hq), .rec709), FileFormat(.proRes(.lt), .hdr),
    ]

    /// Both files of a take, really cut: size, corners, turn and colours.
    @Test(arguments: second, [VideoShape.fourFive, .square]) func bothFilesAreCut(
        format: FileFormat, shape: VideoShape
    ) async throws {
        for rotation in [0, 90] {
            let stage = try Stage()
            defer { stage.remove() }
            let part = try #require(shape.crop(width: 640, height: 360, rotation: rotation))
            #expect(part.width == (shape == .square ? 360 : rotation == 0 ? 288 : 450))
            let light = try frame([0.5, 0.5, 0.5])
            let deep = try format.colour == .hdr
                ? hlgFrame([0.4, 0.4, 0.4])
                : logFrame([0.4, 0.4, 0.4], format: kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)
            try paint(light, part)
            try paint(deep, part)
            let recorder = try stage.recorder(format, shape: shape, rotation: rotation)
            for index in 0..<10 {
                let deadline = Date().addingTimeInterval(20)
                while !recorder.isReady, Date() < deadline { try await Task.sleep(for: .milliseconds(2)) }
                try recorder.append(
                    standard: light, original: format.isOriginal ? deep : light,
                    at: CMTime(value: CMTimeValue(index), timescale: 30))
            }
            let outcome = await recorder.finish()
            _ = await outcome.late?.end.value
            try stage.settle(outcome)
            let name = "\(format.id) \(shape.text) \(rotation)"
            let regia = try await read(
                stage.store.movieURL(try #require(stage.store.forRegia.first).id), isDeep: false)
            check(regia, part, rotation: rotation, "regia, \(name)")
            #expect(regia.tags[kCMFormatDescriptionExtension_TransferFunction as String] as? String
                    == kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
            let other = try await read(try #require(try stage.onDrive().first), isDeep: format.isOriginal)
            check(other, part, rotation: rotation, name)
            let transfer = other.tags[kCMFormatDescriptionExtension_TransferFunction as String] as? String
            let primaries = other.tags[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String
            switch format.colour {
            case .rec709: #expect(transfer == kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
            case .hdr: #expect(transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
            case .log:
                #expect(transfer == nil && primaries == kCMFormatDescriptionColorPrimaries_ITU_R_2020 as String)
                if #available(macOS 14.2, iOS 17.2, *) {
                    #expect(
                        other.tags[kCMFormatDescriptionExtension_LogTransferFunction as String] as? String
                            == kCMFormatDescriptionLogTransferFunction_AppleLog as String)
                }
            }
        }
    }

    /// 9:16 and 16:9 are a turn of the whole frame, as before.
    @Test(arguments: [VideoShape.auto, .tall, .wide]) func theOthersAreWhole(shape: VideoShape) async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(.log, shape: shape, rotation: 90)
        #expect(recorder.cut == nil, "no copy when there is nothing to cut")
        try await stage.record(0..<10, recorder)
        let outcome = await recorder.finish()
        _ = await outcome.late?.end.value
        let seen = try await read(try #require(try stage.onDrive().first), isDeep: true)
        #expect(seen.width == 640 && seen.height == 360 && seen.frames == 10)
    }

    /// Bit by bit, whatever the format of the camera, with its tags.
    @Test(arguments: [
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
    ]) func theCutIsExact(format: OSType) throws {
        let source = try format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
            ? frame([0.7, 0.4, 0.2]) : logFrame([0.7, 0.4, 0.2], format: format)
        CVPixelBufferLockBaseAddress(source, [])
        for plane in 0...1 {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(source, plane)).assumingMemoryBound(to: UInt8.self)
            let count = CVPixelBufferGetBytesPerRowOfPlane(source, plane) * CVPixelBufferGetHeightOfPlane(source, plane)
            for i in 0..<count { base[i] = UInt8.random(in: 0...255) }
        }
        CVPixelBufferUnlockBaseAddress(source, [])
        let part = try #require(VideoShape.fourFive.crop(width: 640, height: 360, rotation: 90))
        let cropper = try FrameCropper()
        // Twice: the second from the same pool.
        for _ in 0..<2 {
            let cut = try cropper.cut(part, of: source)
            #expect(CVPixelBufferGetPixelFormatType(cut) == format)
            #expect(CVPixelBufferGetWidth(cut) == part.width && CVPixelBufferGetHeight(cut) == part.height)
            let depth = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ? 1 : 2
            for (made, whole) in zip(rows(cut, bytes: depth), rows(source, bytes: depth)) {
                #expect(made.count == whole.count)
                #expect(zip(made, whole).allSatisfy { $0 == $1[(part.x * depth)..<((part.x + part.width) * depth)] })
            }
            let tags = (CVBufferCopyAttachments(cut, .shouldPropagate) as? [String: Any])?.keys.sorted()
            #expect(tags == (CVBufferCopyAttachments(source, .shouldPropagate) as? [String: Any])?.keys.sorted())
        }
        #expect(throws: LUTRendererError.self) {
            try cropper.cut(FrameCrop(x: 400, width: 300, height: 360), of: source)
        }
    }

    /// Of both planes, row by row, without the padding. A pair of colours is as
    /// long as the two pixels it is of.
    private func rows(_ buffer: CVPixelBuffer, bytes: Int) -> [[Data]] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        return (0...1).map { plane in
            guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane) else { return [] }
            return (0..<CVPixelBufferGetHeightOfPlane(buffer, plane)).map {
                Data(bytes: base + $0 * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane), count: CVPixelBufferGetWidth(buffer) * bytes)
            }
        }
    }

    private struct CannotCut: Error {}

    /// As one that cannot be converted: left out, and the take goes on.
    @Test func aFrameThatCannotBeCut() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(.log, shape: .square)
        let cut = try #require(recorder.cut)
        try await stage.record(0..<10, recorder)
        recorder.cut = { _ in throw CannotCut() }
        try await stage.record(10..<39, recorder)
        #expect(stage.told.standardMissing == 0)
        // Only the 8 bit ones: the Log goes on.
        recorder.cut = { if CameraCurve.isTenBit($0) { try cut($0) } else { throw CannotCut() } }
        try await stage.record(39..<41, recorder)
        #expect(stage.told.hasOther == [true])
        recorder.cut = cut
        try await stage.record(41..<50, recorder)
        let outcome = await recorder.finish()
        let drive = await outcome.late?.end.value.drive ?? outcome.drive
        #expect(try outcome.phone.first?.result.get().frames == 19)
        #expect(try drive.first?.result.get().frames == 21)
        #expect(stage.told.stops.isEmpty)
    }

    /// The only file has nothing any more: said, never «the Log goes on».
    @Test func noneCanBeCut() async throws {
        let stage = try Stage()
        defer { stage.remove() }
        let recorder = try stage.recorder(.logProRes, usesRegia: false, shape: .fourFive)
        #expect(await recorder.opened())
        try await stage.record(0..<10, recorder)
        recorder.cut = { _ in throw CannotCut() }
        try await stage.record(10..<80, recorder)
        #expect(stage.told.hasOther == [false], "once")
        let outcome = await recorder.finish()
        let drive = await outcome.late?.end.value.drive ?? outcome.drive
        #expect(try drive.first?.result.get().frames == 10)
        #expect(StorageNotice.standardMissing(kept: nil).title == "Il video è senza immagini")
    }
}

/// Through the camera: when it may change, what it weighs.
@MainActor
struct VideoShapeControllerTests {
    private let driver = FakeDriver(.twoLenses)
    private let outside = Outside()
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("shape-\(UUID().uuidString)")

    private func opened() async throws -> CameraController {
        let camera = CameraController(
            driver: driver, store: try RecordingStore(root: root), environment: outside.environment)
        await camera.open(camera: true, microphone: true)
        return camera
    }

    @Test func theSessionStaysAsItIs() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = try await opened()
        let before = driver.calls.filter { $0 == "wide 30" }.count
        for shape in VideoShape.allCases { #expect(await camera.change { $0.shape = shape }) }
        #expect(driver.calls.filter { $0 == "wide 30" }.count == before)
        #expect(await camera.change { $0.shape = .fourFive } && camera.visiblePart.width == 2700.0 / 3840)
        // It is remembered.
        let again = try await opened()
        #expect(again.book.current.shape == .fourFive)
    }

    @Test func notWhileRecording() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = try await opened()
        #expect(await camera.change { $0.shape = .fourFive })
        await camera.record(rotation: 0)
        #expect(camera.visiblePart.width == 0.45, "a 4:5 also lying down")
        #expect(await camera.change { $0.shape = .auto } == false)
        #expect(camera.refusal == .whileRecording([.shape]))
        #expect(camera.refusal?.text.hasSuffix("Ferma la ripresa e riprova (Proporzioni).") == true)
        camera.setFileRotation(90)
        #expect(camera.fileRotation == 0 && camera.visiblePart.width == 0.45, "the file has its shape")
        await camera.stop()
        camera.setFileRotation(90)
        #expect(camera.visiblePart.width == 2700.0 / 3840)
        #expect(await camera.change { $0.shape = .auto } && camera.visiblePart == PreviewGeometry.whole)
    }

    /// Chosen while the camera turns on: it is of the first take. While the
    /// file is being opened it is late.
    @Test func whileItOpens() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (turningOn, openingTheFile) = (Latch(), Latch())
        driver.configuring = turningOn
        driver.opening = openingTheFile
        let camera = CameraController(
            driver: driver, store: try RecordingStore(root: root), environment: outside.environment)
        let opened = Task { await camera.open(camera: true, microphone: true) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(camera.state == .off)
        // It may have to wait for the camera.
        let chosen = Task { await camera.change { $0.shape = .square } }
        try await Task.sleep(for: .milliseconds(20))
        turningOn.open()
        await opened.value
        #expect(await chosen.value)
        #expect(camera.state == .ready && camera.visiblePart.width == 0.5625 && camera.rates[.standard] == 112_500_000)
        driver.whole = RecordedFile(
            url: URL(fileURLWithPath: "/"), seconds: 120, bytes: 300_000_000, frames: 3600, dropped: 0)
        let begun = Task { await camera.record(rotation: 90) }
        try await until { driver.calls.contains("opening") }
        #expect(await camera.change { $0.shape = .auto } == false)
        openingTheFile.open()
        await begun.value
        #expect(camera.state == .recording && camera.visiblePart.width == 0.5625)
        await camera.stop()
        #expect(camera.rates[.standard] == 150_000_000, "measured as a 1:1")
        #expect(await camera.change { $0.shape = .auto } && camera.rates[.standard] == 200_000_000)
        #expect(await camera.change { $0.shape = .fourFive } && camera.rates[.standard] == 140_625_000)
    }

    /// The minutes of one shape say nothing of another.
    @Test func whatItWeighs() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = try await opened()
        func rate() -> Int64 { camera.rates[.standard] }
        let whole = try #require(camera.minutesLeft)
        #expect(rate() == 200_000_000)
        #expect(await camera.change { $0.shape = .fourFive } && rate() == 140_625_000)
        let upright = try #require(camera.minutesLeft)
        camera.setFileRotation(0)
        #expect(rate() == 90_000_000)
        let lying = try #require(camera.minutesLeft)
        #expect(whole < upright && upright < lying)
        driver.whole = RecordedFile(
            url: URL(fileURLWithPath: "/"), seconds: 120, bytes: 500_000_000, frames: 3600, dropped: 0)
        await camera.record(rotation: 90)
        await camera.stop()
        #expect(rate() == 250_000_000, "measured")
        camera.setFileRotation(0)
        #expect(rate() == 90_000_000)
        #expect(await camera.change { $0.shape = .square } && rate() == 112_500_000)
        #expect(await camera.change { $0.shape = .auto } && rate() == 200_000_000)
    }
}
