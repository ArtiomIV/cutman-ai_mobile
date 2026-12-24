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
        let result = router.route(source, isRecording: recording, write: { _ in }, deliver: { screen.show($0.value) })
        if let plain = result.screen { return plain }
        try await settle(router, passes: before + 1)
        return try #require(screen.last)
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
            for split in [PreviewSetup.Split.off, .lut, .candidate(BuiltInLUT.warm.table, intensity: 1), .frozen] {
                let router = try FrameRouter()
                try router.lut.setLUT(table)
                router.lutInVideo = lutInVideo
                router.setPreview(setup { ($0.split, $0.peaking, $0.zebra) = (split, true, true) })
                for isRecording in [false, true] {
                    var written: [CVPixelBuffer] = []
                    let screen = screen
                    let before = try #require(router.composer).passes
                    _ = router.route(
                        source, isRecording: isRecording, write: { written.append($0) },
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

    @Test func aLatePreviewSkipsItsOwnFramesNeverTheFiles() async throws {
        let router = try FrameRouter()
        try router.lut.setLUT(table)
        let composer = try #require(router.composer)
        composer.delay = 0.05
        router.setPreview(setup { $0.split = .lut })
        let source = try frame(red)
        var written = 0
        var slowest = 0.0
        let screen = screen
        for _ in 0..<60 {
            let started = Date()
            let result = router.route(
                source, isRecording: true, write: { _ in written += 1 }, deliver: { screen.show($0.value) })
            slowest = max(slowest, Date().timeIntervalSince(started))
            #expect(result.screen == nil, "never the frame without its drawing: it would flicker")
            try await Task.sleep(for: .milliseconds(4))
        }
        #expect(written == 60)
        #expect(slowest < 0.045, "a frame waited for the screen: \(slowest)")
        try await Task.sleep(for: .milliseconds(100))
        #expect(screen.count > 1 && screen.count < 30)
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

    // MARK: - The still half

    @Test func theLeftStaysAsItWas() async throws {
        let router = try FrameRouter()
        router.setPreview(setup { $0.split = .frozen })
        let dark = SIMD3<Float>(repeating: 0.2)
        let light = SIMD3<Float>(repeating: 0.8)
        func halves(_ picture: CVPixelBuffer) throws -> [Float] {
            [try color(of: picture, x: 10, y: 100).y, try color(of: picture, x: 600, y: 100).y].map {
                ($0 * 10).rounded() / 10
            }
        }
        #expect(try halves(await picture(router, frame(dark))) == [0.2, 0.2])
        #expect(try halves(await picture(router, frame(light))) == [0.2, 0.8])
        #expect(try halves(await picture(router, frame(dark))) == [0.2, 0.2])
        // Turning the phone does not take a new one.
        router.setPreview(setup { ($0.split, $0.rotation) = (.frozen, 180) })
        #expect(try halves(await picture(router, frame(light))) == [0.8, 0.2])
        // Let go of: the memory too. Asked again: a new one.
        router.setPreview(setup { _ in })
        #expect(router.composer?.isFrozen == false)
        #expect(try halves(await picture(router, frame(light))) == [0.8, 0.8])
        router.setPreview(setup { $0.split = .frozen })
        #expect(try halves(await picture(router, frame(light))) == [0.8, 0.8])
        #expect(try halves(await picture(router, frame(dark))) == [0.8, 0.2])
    }

    @Test func aRecordingNeverHasAStillHalf() async throws {
        let router = try FrameRouter()
        router.setPreview(setup { $0.split = .frozen })
        _ = try await picture(router, frame(red))
        #expect(router.composer?.isFrozen == true)
        let source = try frame(SIMD3(repeating: 0.8))
        #expect(try await picture(router, source, recording: true) === source)
        #expect(router.composer?.isFrozen == false)
        #expect(try await picture(router, source) === source, "nor after it")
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
        #expect(driver.previews.suffix(2).map(\.split) == [.off, .frozen], "another control: a new one")
        #expect(camera.comparison?.left == "Prima · 1/50")
        camera.endAdjusting()
        #expect(camera.comparison == nil && driver.previews.last?.split == .off)
        #expect(await camera.beginAdjusting(.focus) == false)
        #expect(driver.previews.last?.split == .off)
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
