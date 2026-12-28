import CoreVideo
import Foundation
import Testing

@testable import CutmanCamera

/// The frame's way on the real GPU. `t` = a router and the screen after it.
@Suite(.serialized) struct PreviewTests {
    private let screen = Screen()
    private let red = SIMD3<Float>(0.7, 0.2, 0.2)
    private let table = BuiltInLUT.cold.table

    private func setup(_ edit: (inout PreviewSetup) -> Void) -> PreviewSetup {
        var setup = PreviewSetup()
        setup.rotation = 0
        edit(&setup)
        return setup
    }

    private func settle(_ router: FrameRouter, passes: Int) async throws {
        let composer = try #require(router.composer)
        for _ in 0..<2000 where composer.passes < passes || screen.count < passes {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(composer.passes == passes && composer.failures == 0)
    }

    /// Routes one frame and waits for its picture.
    private func picture(
        _ router: FrameRouter, _ source: CVPixelBuffer, recording: Bool = false
    ) async throws -> CVPixelBuffer {
        let before = router.composer?.passes ?? 0
        let screen = screen
        let result = router.route(
            source, isRecording: recording, write: { _ in }, deliver: { screen.show($0.value) })
        if let plain = result.screen { return plain }
        try await settle(router, passes: before + 1)
        return try #require(screen.last)
    }

    /// The left's own frame: the one before the finger touches the slider.
    private func start(_ router: FrameRouter, from before: CVPixelBuffer) async throws {
        router.setPreview(setup { _ in })
        router.setPreview(setup { $0.split = .before })
        _ = try await picture(router, before)
    }

    // MARK: - The file

    /// Rule number one: whatever is on the screen, the file gets the same
    /// bytes as with nothing on it.
    @Test(arguments: [true, false]) func nothingOfTheScreenReachesTheFile(lutInVideo: Bool) async throws {
        let source = try chart()
        let untouched = try bytes(of: source)
        let plain = try LUTRenderer()
        for table in [nil, table] {
            try plain.setLUT(table)
            let wanted = try bytes(of: lutInVideo ? plain.render(source) : source)
            for split in [PreviewSetup.Split.off, .lut, .candidate(BuiltInLUT.warm.table, intensity: 1), .before] {
                let router = try FrameRouter()
                try router.lut.setLUT(table)
                router.lutInVideo = lutInVideo
                router.setPreview(setup { ($0.split, $0.peaking, $0.zebra) = (split, true, true) })
                for isRecording in [false, true] {
                    var written: [CVPixelBuffer] = []
                    let screen = screen
                    let before = try #require(router.composer).passes
                    _ = router.route(
                        source, isRecording: isRecording,
                        write: { if let frame = $0 { written.append(frame) } },
                        deliver: { screen.show($0.value) })
                    // After the drawing is over: it could have come late.
                    for _ in 0..<2000 where router.composer?.passes == before { try await Task.sleep(for: .milliseconds(1)) }
                    #expect(router.composer?.passes == before + 1, "something was drawn")
                    #expect(written.count == 1)
                    #expect(try bytes(of: written[0]) == wanted, "\(split) recording \(isRecording)")
                    if table == nil || !lutInVideo { #expect(written[0] === source) }
                    #expect(try bytes(of: #require(screen.last)) != wanted, "the drawing is on the screen")
                }
            }
        }
        #expect(try bytes(of: source) == untouched)
    }

    /// The same for the Log, where the screen has its own passes over the
    /// frame that is converted for the file.
    @Test(arguments: [true, false]) func nothingOfTheStillReachesTheFileOfALog(lutInVideo: Bool) async throws {
        let source = try logFrame([0.6, 0.55, 0.5])
        let plain = try LUTRenderer()
        try plain.setLUT(table)
        let wanted = try bytes(of: plain.render(source, withLUT: lutInVideo))
        let router = try FrameRouter()
        try router.lut.setLUT(table)
        router.lutInVideo = lutInVideo
        for (step, light) in ([0.2, 0.3, 0.8] as [Float]).enumerated() {
            try await start(router, from: logFrame(SIMD3(repeating: light)))
            var written: CVPixelBuffer?
            let screen = screen
            _ = router.route(
                source, isRecording: false, write: { written = $0 }, deliver: { screen.show($0.value) })
            try await settle(router, passes: step + 1)
            #expect(try bytes(of: #require(written)) == wanted, "\(light)")
            #expect(try bytes(of: #require(screen.last)) != wanted, "the drawing is on the screen")
            router.setPreview(setup { _ in })
        }
    }

    /// The pass ends only when the test says so: a frame that waited for it
    /// would never come back.
    @Test(.timeLimit(.minutes(1))) func aLatePreviewSkipsItsOwnFramesNeverTheFiles() async throws {
        let router = try FrameRouter()
        try router.lut.setLUT(table)
        let composer = try #require(router.composer)
        let gate = DispatchGroup()
        gate.enter()
        composer.gate = gate
        router.setPreview(setup { $0.split = .lut })
        let source = try frame(red)
        var written = 0
        let screen = screen
        for _ in 0..<60 {
            let result = router.route(
                source, isRecording: true, write: { _ in written += 1 }, deliver: { screen.show($0.value) })
            #expect(result.screen == nil, "never the frame without its drawing: it would flicker")
        }
        #expect(written == 60 && composer.passes == 0 && screen.count == 0)
        gate.leave()
        try await settle(router, passes: 1)
        #expect(screen.count == 1, "the others were skipped")
        _ = router.route(source, isRecording: true, write: { _ in }, deliver: { screen.show($0.value) })
        try await settle(router, passes: 2)
        #expect(screen.count == 2, "and it goes on")
    }

    @Test func offCostsNothing() throws {
        let router = try FrameRouter()
        try router.lut.setLUT(table)
        router.setPreview(setup { $0.rotation = 270 })
        var written: CVPixelBuffer?
        for _ in 0..<5 {
            let result = router.route(
                try frame(red), isRecording: true, write: { written = $0 }, deliver: { _ in Issue.record("drawn") })
            #expect(result.screen === written, "the very frame of the file")
        }
        #expect(router.composer?.passes == 0)
    }

    /// The still costs one drawing a frame. A Log is not converted twice for
    /// it, as it is to compare LUTs.
    @Test func theStillCostsOneDrawing() async throws {
        let gpu = try LUTRenderer()
        try gpu.setLUT(table)
        var renders = 0
        let router = try FrameRouter { frame, withLUT in
            renders += 1
            return try gpu.render(frame, withLUT: withLUT)
        }
        try router.lut.setLUT(table)
        let source = try logFrame([0.5, 0.5, 0.5])
        router.setPreview(setup { $0.split = .before })
        _ = try await picture(router, source)
        #expect(router.composer?.passes == 0 && renders == 1, "the first is the still itself")
        for _ in 0..<3 { _ = try await picture(router, source) }
        #expect(router.composer?.passes == 3 && renders == 4)
        router.setPreview(setup { $0.split = .lut })
        _ = try await picture(router, source)
        #expect(renders == 6, "with and without")
    }

    /// The frames it drew on are given back, once, when nothing is drawn.
    @Test func plainGivesTheMemoryBack() async throws {
        let router = try FrameRouter()
        let composer = try #require(router.composer)
        try await start(router, from: frame(red))
        _ = try await picture(router, frame(red))
        #expect(composer.holdsMemory && composer.flushes == 0)
        router.setPreview(setup { _ in })
        for _ in 0..<3 { _ = try await picture(router, frame(red)) }
        #expect(!composer.holdsMemory && composer.flushes == 1)
        // Not under a pass that is still running: at the first frame after it.
        let gate = DispatchGroup()
        gate.enter()
        composer.gate = gate
        router.setPreview(setup { $0.zebra = true })
        let screen = screen
        _ = router.route(try frame(red), isRecording: false, write: { _ in }, deliver: { screen.show($0.value) })
        router.setPreview(setup { _ in })
        _ = router.route(try frame(red), isRecording: false, write: { _ in }, deliver: { _ in })
        #expect(composer.holdsMemory && composer.flushes == 1)
        gate.leave()
        try await settle(router, passes: 2)
        _ = try await picture(router, frame(red))
        #expect(!composer.holdsMemory && composer.flushes == 2)
    }

    // MARK: - The halves

    /// Left on the SCREEN, whichever way the phone is held.
    @Test(arguments: [0, 90, 180, 270]) func leftWithoutRightWith(rotation: Int) async throws {
        let router = try FrameRouter()
        try router.lut.setLUT(table)
        router.setPreview(setup { ($0.split, $0.rotation) = (.lut, rotation) })
        let source = try frame(red)
        let made = try await picture(router, source)
        let before = try color(of: source, x: 0, y: 0)
        let after = table.color(for: before)
        let turned = rotation % 180 == 90
        let view = turned ? CGSize(width: 360, height: 640) : CGSize(width: 640, height: 360)
        let geometry = PreviewGeometry(frame: CGSize(width: 640, height: 360), view: view, rotation: rotation)
        for (x, wanted) in [(0.02, before), (0.48, before), (0.52, after), (0.98, after)] {
            for y in [0.03, 0.5, 0.97] {
                let point = try #require(
                    geometry.sensorPoint(at: CGPoint(x: x * view.width, y: y * view.height)))
                #expect(ScreenAxis(rotation: rotation).isLeft(SIMD2<Float>(point)) == (x < 0.5))
                let seen = try color(of: made, x: Int(point.x * 639), y: Int(point.y * 359))
                #expect(abs(seen - wanted).max() <= 3.0 / 255, "\(rotation)°, \(x),\(y)")
            }
        }
    }

    /// The candidate looks as it will once saved, whatever LUT is in use.
    @Test func theCandidateIsWhatItWillBe() async throws {
        let router = try FrameRouter()
        try router.lut.setLUT(table)
        let candidate = BuiltInLUT.contrast.table
        router.setPreview(setup { $0.split = .candidate(candidate, intensity: 1) })
        let source = try chart()
        let made = try bytes(of: try await picture(router, source))
        let saved = try LUTRenderer()
        try saved.setLUT(candidate)
        let wanted = try bytes(of: saved.render(source))
        let original = try bytes(of: source)
        for plane in 0...1 {
            for start in stride(from: 0, to: made[plane].count, by: 640) {
                #expect(made[plane][start..<start + 320] == original[plane][start..<start + 320])
                #expect(made[plane][start + 320..<start + 640] == wanted[plane][start + 320..<start + 640])
            }
        }
    }

    // MARK: - The picture of before

    /// Half of every row, both planes: the left of the screen at 0 degrees.
    private func side(_ picture: CVPixelBuffer, left: Bool) throws -> [[UInt8]] {
        try bytes(of: picture).map { plane in
            stride(from: 0, to: plane.count, by: 640).flatMap { plane[$0 + (left ? 0 : 320)..<$0 + (left ? 320 : 640)] }
        }
    }

    /// The defect of 27 and 28/12: moving the ISO the half of before changed,
    /// then flickered. Whatever the camera does, back over the start too, it
    /// is the same picture to the byte; the right is the camera's.
    @Test(arguments: [nil, BuiltInLUT.cold.table] as [CubeLUT?]) func theLeftIsStill(table: CubeLUT?) async throws {
        let router = try FrameRouter()
        try router.lut.setLUT(table)
        let before = try chart()
        let still = try side(router.lut.render(before), left: true)
        try await start(router, from: before)
        for light in [0.45, 0.5, 0.62, 0.8, 0.5, 0.3, 0.02, 0.98] as [Float] {
            let now = try frame(SIMD3(light, light * 0.9, light * 0.8))
            let made = try await picture(router, now)
            #expect(try side(made, left: true) == still, "\(light)")
            #expect(try side(made, left: false) == side(router.lut.render(now), left: false), "\(light)")
        }
    }

    /// A Log and an HDR: the still is already in the colours of the screen.
    @Test(arguments: [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange])
    func inTenBits(format: OSType) async throws {
        for isHDR in [false, true] {
            func made(_ rgb: SIMD3<Float>) throws -> CVPixelBuffer {
                isHDR ? try hlgFrame(rgb, format: format) : try logFrame(rgb, format: format)
            }
            let router = try FrameRouter()
            let before = try made([0.45, 0.42, 0.4])
            let still = try side(router.lut.render(before), left: true)
            try await start(router, from: before)
            for light in [0.6, 0.3, 0.9] as [Float] {
                let seen = try await picture(router, made(SIMD3(repeating: light)))
                #expect(try side(seen, left: true) == still, "\(isHDR) \(light)")
            }
        }
    }

    /// The camera writes its next frames over the ones it had: the still is a
    /// copy, not one of them.
    @Test func theCameraGetsItsFrameBack() async throws {
        let router = try FrameRouter()
        let source = try frame(SIMD3(repeating: 0.3))
        let still = try side(source, left: true)
        try await start(router, from: source)
        try fill(source, columns: 1, colours: [SIMD3(repeating: 0.8)])
        #expect(try side(await picture(router, source), left: true) == still)
    }

    /// The two halves are one picture, to the byte, LUT included.
    @Test func nothingChangedNothingToSee() async throws {
        let router = try FrameRouter()
        try router.lut.setLUT(table)
        let source = try chart()
        // With the aids it is drawn all the same: never over the still.
        for peaking in [false, true] {
            router.setPreview(setup { _ in })
            router.setPreview(setup { ($0.split, $0.peaking) = (.before, peaking) })
            let wanted = try router.lut.render(source)
            for _ in 0..<2 {
                let made = try await picture(router, source)
                #expect(try side(made, left: true) == side(wanted, left: true))
                #expect(try (bytes(of: made) == bytes(of: wanted)) == !peaking)
            }
        }
    }

    /// Another finger, another picture; turning the phone keeps it.
    @Test func anotherFingerStartsAgain() async throws {
        let router = try FrameRouter()
        func left(_ value: Float) async throws -> Float {
            try color(of: await picture(router, frame(SIMD3(repeating: value))), x: 10, y: 100).y
        }
        try await start(router, from: frame(SIMD3(repeating: 0.3)))
        #expect(try await Swift.abs(left(0.6) - 0.3) < 0.01)
        router.setPreview(setup { ($0.split, $0.zebra) = (.before, true) })
        #expect(try await Swift.abs(left(0.6) - 0.3) < 0.01, "the same finger")
        // Off and on with no frame in between.
        router.setPreview(setup { _ in })
        router.setPreview(setup { $0.split = .before })
        #expect(try await Swift.abs(left(0.6) - 0.6) < 0.01)
        #expect(try await Swift.abs(left(0.8) - 0.6) < 0.01, "another finger")
    }

    /// The still is kept also when its frame finds the screen busy: the next
    /// one may already have the change.
    @Test func theStillDoesNotWaitForTheScreen() async throws {
        let router = try FrameRouter()
        let composer = try #require(router.composer)
        let gate = DispatchGroup()
        gate.enter()
        composer.gate = gate
        router.setPreview(setup { $0.zebra = true })
        let screen = screen
        func route(_ value: Float) throws {
            _ = router.route(
                try frame(SIMD3(repeating: value)), isRecording: false, write: { _ in },
                deliver: { screen.show($0.value) })
        }
        try route(0.5)
        router.setPreview(setup { $0.split = .before })
        try route(0.3)
        gate.leave()
        try await settle(router, passes: 1)
        composer.gate = nil
        let made = try await picture(router, frame(SIMD3(repeating: 0.7)))
        #expect(try Swift.abs(color(of: made, x: 10, y: 100).y - 0.3) < 0.01)
        #expect(try Swift.abs(color(of: made, x: 600, y: 100).y - 0.7) < 0.01)
    }

    /// Left on the screen, whichever way the phone is held.
    @Test func itTurnsWithThePhone() async throws {
        let router = try FrameRouter()
        for rotation in [0, 180] {
            router.setPreview(setup { _ in })
            router.setPreview(setup { ($0.split, $0.rotation) = (.before, rotation) })
            _ = try await picture(router, frame(SIMD3(repeating: 0.3)))
            let made = try await picture(router, frame(SIMD3(repeating: 0.6)))
            let (low, high) = (try color(of: made, x: 10, y: 100).y, try color(of: made, x: 600, y: 100).y)
            #expect((low < high) == (rotation == 0))
        }
    }

    @Test func aRecordingShowsWhatItRecords() async throws {
        let router = try FrameRouter()
        try await start(router, from: frame(SIMD3(repeating: 0.4)))
        let source = try frame(SIMD3(repeating: 0.8))
        #expect(try await picture(router, source) !== source)
        #expect(try await picture(router, source, recording: true) === source)
        #expect(try await picture(router, source) === source, "nor after it")
    }

    // MARK: - Aids

    private func isGreen(_ color: SIMD3<Float>) -> Bool { color.y > 0.9 && color.x < 0.2 && color.z < 0.4 }

    /// Two edges between the same greys, one sharp and one out of focus.
    @Test(arguments: [1, 6]) func onlySharpEdgesAreGreen(scale: Int) async throws {
        let (width, height) = (640 * scale, 360 * scale)
        let source = try frame(SIMD3(repeating: 0.3), width: width, height: height)
        CVPixelBufferLockBaseAddress(source, [])
        let luma = try #require(CVPixelBufferGetBaseAddressOfPlane(source, 0)).assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            for x in 0..<width {
                let step: Float = x < width / 4 ? 0 : 1
                // Back down slowly around 3/4.
                let slope = ((Float(x) / Float(scale) - 460) / 40).clamped(to: 0...1)
                luma[y * CVPixelBufferGetBytesPerRowOfPlane(source, 0) + x] =
                    UInt8(((0.3 + 0.4 * (step - slope)) * 219 + 16).rounded())
            }
        }
        CVPixelBufferUnlockBaseAddress(source, [])
        let router = try FrameRouter()
        router.setPreview(setup { $0.peaking = true })
        let made = try await picture(router, source)
        for y in [2, height / 2, height - 3] {
            let green = try (0..<width).filter { isGreen(try color(of: made, x: $0, y: y)) }
            #expect(!green.isEmpty && green.count <= 4 * max(1, scale), "\(green.count) wide")
            #expect(green.allSatisfy { Swift.abs($0 - width / 4) <= 2 * max(1, scale) }, "the soft one stays")
        }
    }

    /// Before the LUT: one that darkens does not hide a burnt sky, one that
    /// brightens does not make one.
    @Test func zebraIsAboutTheSensor() async throws {
        let router = try FrameRouter()
        router.setPreview(setup { $0.zebra = true })
        func dark(_ grey: Float, _ table: CubeLUT) async throws -> Double {
            try router.lut.setLUT(table)
            let made = try await picture(router, frame(SIMD3(repeating: grey)))
            let row = try (0..<640).map { try color(of: made, x: $0, y: 100).y }
            return Double(row.filter { $0 < 0.12 }.count) / 640
        }
        let darker = CubeLUT { $0 * 0.5 }
        let brighter = CubeLUT { ($0 * 2).clamped(lowerBound: .zero, upperBound: .one) }
        #expect(try await Swift.abs(dark(1, darker) - 0.5) < 0.05, "half stripe, half picture")
        #expect(try await dark(0.9, brighter) == 0)
    }

    private func chart() throws -> CVPixelBuffer {
        let source = try frame(.zero)
        let colours: [SIMD3<Float>] = (0..<24).map {
            SIMD3([0.05, 0.5, 0.98][$0 % 3], [0.25, 0.55, 0.98][($0 / 3) % 3], $0 < 12 ? 0.3 : 0.98)
        }
        try fill(source, columns: 6, colours: colours)
        return source
    }
}

@MainActor
struct ComparisonTests {
    private let outside = Outside()
    private let driver = FakeDriver(.twoLenses)

    private func opened() async throws -> CameraController {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctl-\(UUID().uuidString)")
        let camera = CameraController(
            driver: driver, store: try RecordingStore(root: root), environment: outside.environment)
        await camera.open(camera: true, microphone: true)
        return camera
    }

    @Test func theLUTAlsoWhileRecording() async throws {
        let camera = try await opened()
        #expect(!camera.compareLUT(true), "nothing to compare with «Nessuno»")
        await camera.change { $0.lutID = BuiltInLUT.warm.rawValue }
        await camera.record(rotation: 90)
        #expect(camera.compareLUT(true))
        #expect(driver.previews.last?.split == .lut)
        #expect(camera.comparison == Comparison(kind: .lut, left: "Senza LUT", right: "Con il LUT"))
        camera.setPreviewRotation(180)
        #expect(driver.previews.last?.rotation == 180 && driver.previews.last?.split == .lut)
        await camera.change { $0.lutID = nil }
        #expect(camera.comparison == nil && driver.previews.last?.split == .off)
        await camera.stop()
    }

    @Test func thePictureOfBefore() async throws {
        let camera = try await opened()
        driver.now = CameraReadout(iso: 640, shutter: 0.02, lensPosition: 0.5, white: WhiteBalance(kelvin: 5000))
        #expect(await camera.beginAdjusting(.iso))
        await camera.change { $0.iso = .fixed(1600) }
        #expect(
            camera.comparison == Comparison(kind: .adjusting(.iso), left: "Prima · ISO 640", right: "Adesso · ISO 1600"))
        let calls = driver.previews.count
        #expect(await camera.beginAdjusting(.iso))
        #expect(driver.previews.count == calls, "one picture of before, not one per step")
        #expect(await camera.beginAdjusting(.shutter))
        #expect(driver.previews.suffix(2).map(\.split) == [.off, .before], "another control: a new one")
        #expect(camera.comparison?.left == "Prima · 1/50")
        camera.endAdjusting()
        #expect(camera.comparison == nil && driver.previews.last?.split == .off)
        #expect(await camera.beginAdjusting(.focus) == false)
        #expect(driver.previews.last?.split == .off)
    }

    @Test("to focus the picture is whole at once, also right after a tap on an ISO")
    func focusAfterAnother() async throws {
        let camera = try await opened()
        #expect(await camera.beginAdjusting(.iso))
        #expect(await camera.beginAdjusting(.focus) == false)
        #expect(camera.comparison == nil && driver.previews.last?.split == .off)
    }

    @Test("a camera that starts again has no picture of before")
    func anotherFormat() async throws {
        let camera = try await opened()
        #expect(await camera.beginAdjusting(.iso))
        await camera.change { $0.iso = .fixed(1600) }
        #expect(camera.comparison != nil)
        #expect(await camera.change { $0.wantedFPS = 60 })
        #expect(camera.comparison == nil && driver.previews.last?.split == .off)
    }

    /// Let go of while the camera was still telling the value of before.
    @Test(arguments: ["finger", "all", "record", "close"]) func lettingGoEarly(how: String) async throws {
        let camera = try await opened()
        let latch = Latch()
        driver.reading = latch
        let asked = Task { await camera.beginAdjusting(.iso) }
        while driver.readoutsAsked == 0 { await Task.yield() }
        switch how {
        case "finger": camera.endAdjusting()
        case "all": camera.endComparisons()
        // Also when the camera is ready again before the answer comes.
        case "record":
            await camera.record(rotation: 90)
            await camera.stop()
        default:
            await camera.close()
            await camera.open(camera: true, microphone: true)
        }
        #expect(camera.state == .ready)
        latch.open()
        #expect(await asked.value == false)
        #expect(camera.comparison == nil && !driver.previews.contains { $0.split == .before })
        driver.reading = nil
        #expect(await camera.beginAdjusting(.iso), "the next touch works")
    }

    /// A slider sends many: the first answer counts, not the last.
    @Test func manyTouchesOnePicture() async throws {
        let camera = try await opened()
        let latch = Latch()
        driver.reading = latch
        let first = Task { await camera.beginAdjusting(.iso) }
        while driver.readoutsAsked == 0 { await Task.yield() }
        let second = Task { await camera.beginAdjusting(.iso) }
        while driver.readoutsAsked == 1 { await Task.yield() }
        latch.open()
        #expect(await first.value)
        #expect(await second.value)
        #expect(driver.previews.filter { $0.split == .before }.count == 1)
    }

    @Test func neverWhileRecording() async throws {
        let camera = try await opened()
        #expect(await camera.beginAdjusting(.iso))
        await camera.record(rotation: 90)
        #expect(camera.comparison == nil && driver.previews.last?.split == .off)
        #expect(await camera.beginAdjusting(.iso) == false)
        #expect(await camera.change { $0.iso = .fixed(1600) }, "the control works the same")
        #expect(driver.previews.last?.split == .off)
        await camera.stop()
    }

    @Test func aFastRecordingHasTheWholePhone() async throws {
        let camera = try await opened()
        await camera.change {
            $0.lutID = BuiltInLUT.warm.rawValue
            $0.wantedFPS = 120
        }
        #expect(camera.compareLUT(true))
        await camera.record(rotation: 90)
        #expect(driver.previews.last?.split == .off && camera.comparison == nil && !camera.canCompareLUT)
        #expect(camera.compareOffText == "Mentre registri a 120 fps il confronto è spento.")
        await camera.stop()
        #expect(driver.previews.last?.split == .lut && camera.comparison?.kind == .lut && camera.compareOffText == nil)
    }

    /// The clean screen: the file never knows, what was on comes back.
    @Test func onlyThePicture() async throws {
        let camera = try await opened()
        await camera.change { $0.lutID = BuiltInLUT.warm.rawValue }
        camera.compareLUT(true)
        camera.setAids { $0.zebra = true }
        await camera.record(rotation: 90)
        let calls = driver.calls
        camera.showOnlyPicture(true)
        #expect(driver.previews.last?.split == .off && driver.previews.last?.zebra == false && camera.comparison == nil)
        camera.setPreviewRotation(180)
        #expect(driver.previews.last?.rotation == 180, "it still turns")
        #expect(camera.aids.zebra && camera.isComparingLUT)
        camera.showOnlyPicture(false)
        #expect(driver.previews.last?.split == .lut && driver.previews.last?.zebra == true)
        #expect(driver.calls == calls && camera.state == .recording)
        await camera.stop()
    }

    @Test func closingPutsEverythingAway() async throws {
        let camera = try await opened()
        camera.preview(BuiltInLUT.cold.table)
        #expect(camera.comparison?.kind == .candidate && camera.comparison?.right == "Dopo")
        #expect(camera.book.current.lutID == nil, "only on the screen")
        await camera.close()
        #expect(camera.comparison == nil && driver.previews.last?.split == .off)
        camera.preview(BuiltInLUT.cold.table)
        #expect(camera.comparison == nil)
    }
}
