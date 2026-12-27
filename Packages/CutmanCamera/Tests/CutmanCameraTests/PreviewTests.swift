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
        _ router: FrameRouter, _ source: CVPixelBuffer, recording: Bool = false, light: LightChange? = nil
    ) async throws -> CVPixelBuffer {
        let before = router.composer?.passes ?? 0
        let screen = screen
        let result = router.route(
            source, isRecording: recording, light: light, write: { _ in }, deliver: { screen.show($0.value) })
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
                        source, isRecording: isRecording, light: Self.dimmer,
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
    @Test(arguments: [true, false]) func nothingOfTheLightReachesTheFileOfALog(lutInVideo: Bool) async throws {
        let source = try logFrame([0.6, 0.55, 0.5])
        let plain = try LUTRenderer()
        try plain.setLUT(table)
        let wanted = try bytes(of: plain.render(source, withLUT: lutInVideo))
        let router = try FrameRouter()
        try router.lut.setLUT(table)
        router.lutInVideo = lutInVideo
        for (step, times) in ([0.5, 2, 40] as [Float]).enumerated() {
            router.setPreview(setup { $0.split = .before })
            var written: CVPixelBuffer?
            let screen = screen
            _ = router.route(
                source, isRecording: false, light: LightChange(times: SIMD3(repeating: times)),
                write: { written = $0 }, deliver: { screen.show($0.value) })
            try await settle(router, passes: step + 1)
            #expect(try bytes(of: #require(written)) == wanted, "\(times)")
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

    /// The light of before costs one drawing a frame, and none until something
    /// changed. A Log is not converted twice for it, as it is to compare LUTs.
    @Test func theLightOfBeforeCostsOneDrawing() async throws {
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
        for light in [nil, LightChange(times: .one)] {
            _ = try await picture(router, source, light: light)
            #expect(router.composer?.passes == 0 && router.composer?.holdsMemory == false)
        }
        #expect(renders == 2)
        for _ in 0..<3 { _ = try await picture(router, source, light: Self.dimmer) }
        #expect(router.composer?.passes == 3 && renders == 5)
        router.setPreview(setup { $0.split = .lut })
        _ = try await picture(router, source)
        #expect(renders == 7, "with and without")
    }

    /// The frames it drew on are given back, once, when nothing is drawn.
    @Test func plainGivesTheMemoryBack() async throws {
        let router = try FrameRouter()
        let composer = try #require(router.composer)
        router.setPreview(setup { $0.split = .before })
        _ = try await picture(router, frame(red), light: Self.dimmer)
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

    // MARK: - The light of before

    /// Before there was half the light of now.
    private static let dimmer = LightChange(times: [0.5, 0.5, 0.5])

    /// ITU-R BT.709 there and back, with the light multiplied in between.
    private func relit(_ rgb: SIMD3<Float>, _ gain: SIMD3<Float>) -> SIMD3<Float> {
        func one(_ v: Float, _ gain: Float) -> Float {
            let light = (v < 0.081 ? v / 4.5 : pow((v + 0.099) / 1.099, 1 / 0.45)) * gain
            return min(1, light < 0.018 ? 4.5 * light : 1.099 * pow(light, 0.45) - 0.099)
        }
        return SIMD3(one(rgb.x, gain.x), one(rgb.y, gain.y), one(rgb.z, gain.z))
    }

    private func halves(_ picture: CVPixelBuffer) throws -> (left: SIMD3<Float>, right: SIMD3<Float>) {
        (try color(of: picture, x: 10, y: 100), try color(of: picture, x: 600, y: 100))
    }

    /// The left moves with the frame, in the light of before; the right is
    /// the frame itself. Five stops down, three up.
    @Test(
        arguments: [
            [0.5, 0.5, 0.5], [2, 2, 2], [0.7, 1, 1.4], [4, 4, 4], [0.25, 0.25, 0.25], [8, 8, 8], [0.03, 0.03, 0.03],
        ] as [SIMD3<Float>])
    func theLeftIsLiveInTheLightOfBefore(gain: SIMD3<Float>) async throws {
        let router = try FrameRouter()
        router.setPreview(setup { $0.split = .before })
        for colour in [[0.2, 0.2, 0.2], [0.35, 0.3, 0.25], [0.05, 0.06, 0.07]] as [SIMD3<Float>] {
            let source = try frame(colour)
            let seen = try color(of: source, x: 10, y: 100)
            let made = try halves(await picture(router, source, light: LightChange(times: gain)))
            let wanted = relit(seen, gain)
            #expect(abs(made.left - wanted).max() < 4.0 / 255, "\(made.left), not \(wanted)")
            #expect(made.right == seen)
        }
    }

    /// Against the frame the sensor gave before, not against the formula: grey,
    /// skins, gloves, under every change. Up to two stops nobody sees the
    /// difference; at three the 8 bits of the dark tones begin to show.
    @Test func asTheSensorSawItBefore() async throws {
        let scene: [SIMD3<Float>] = [
            [0.18, 0.18, 0.18], [0.42, 0.22, 0.13], [0.12, 0.06, 0.035], [0.45, 0.05, 0.04], [0.04, 0.08, 0.45],
        ]
        let changes: [(now: SensorLight, tolerance: Float)] = [
            (SensorLight(exposure: 64, white: [2, 1, 1.5]), 4), (SensorLight(exposure: 16, white: [2, 1, 1.5]), 4),
            (SensorLight(exposure: 8, white: [2, 1, 1.5]), 4), (SensorLight(exposure: 4, white: [2, 1, 1.5]), 8),
            // Kelvin, warmer and colder, then with the ISO as well.
            (SensorLight(exposure: 32, white: [1.3, 1, 2.4]), 4), (SensorLight(exposure: 32, white: [3, 1, 1]), 4),
            (SensorLight(exposure: 16, white: [1.3, 1, 2]), 4),
        ]
        let start = SensorLight(exposure: 32, white: [2, 1, 1.5])
        let router = try FrameRouter()
        router.setPreview(setup { $0.split = .before })
        for (now, tolerance) in changes {
            for light in scene {
                let more = Float(now.exposure / start.exposure) * (now.white / start.white)
                // Too bright now: what is lost is another test.
                guard (light * more).max() < 0.9 else { continue }
                let before = relit(.one, light)
                let made = try halves(
                    await picture(router, frame(relit(.one, light * more)), light: LightChange(start: start, now: now)))
                #expect(abs(made.left - before).max() * 255 < tolerance, "\(now) \(light): \(made.left), not \(before)")
            }
        }
    }

    /// However far the slider goes the two halves move together: the left is
    /// never a picture of another moment.
    @Test(arguments: [0.001, 0.03, 0.4, 3, 8, 40, 1000] as [Float]) func bothHalvesFollowTheCamera(times: Float) async throws {
        for curve in [CameraCurve.rec709, .appleLog, .hlg] {
            let router = try FrameRouter()
            router.setPreview(setup { $0.split = .before })
            var seen: [(left: SIMD3<Float>, right: SIMD3<Float>)] = []
            // The scene gets brighter, then dark again.
            for grey in [0.55, 0.75, 0.55] as [Float] {
                let colour = SIMD3(repeating: grey)
                let source =
                    switch curve {
                    case .rec709: try frame(colour)
                    case .appleLog: try logFrame(colour)
                    case .hlg: try hlgFrame(colour)
                    }
                let light = LightChange(times: SIMD3(repeating: times))
                seen.append(try halves(await picture(router, source, light: light)))
            }
            #expect(seen[1].right.y > seen[0].right.y + 0.1)
            // Black and white have nowhere to go.
            if times > 0.01, times < 2 { #expect(seen[1].left.y > seen[0].left.y + 0.02, "\(times) \(curve)") }
            #expect(seen[1].left.y >= seen[0].left.y)
            #expect(seen[2].left == seen[0].left && seen[2].right == seen[0].right)
            #expect(seen.allSatisfy { times > 1 ? $0.left.y >= $0.right.y : $0.left.y <= $0.right.y })
        }
    }

    /// Past three stops up it stays at its best: no grain, no other colours.
    @Test func tooDarkStaysAtItsBest() async throws {
        let router = try FrameRouter()
        router.setPreview(setup { $0.split = .before })
        let skin = try frame([0.12, 0.08, 0.06])
        let best = try halves(await picture(router, skin, light: LightChange(times: [8, 8, 8]))).left
        for times in [9, 30, 5000] as [Float] {
            #expect(try halves(await picture(router, skin, light: LightChange(times: .init(repeating: times)))).left == best)
        }
        #expect(best.x > best.y && best.y > best.z)
    }

    /// The two halves are one picture, to the byte, LUT included.
    @Test func nothingChangedNothingToSee() async throws {
        let router = try FrameRouter()
        try router.lut.setLUT(table)
        let source = try chart()
        // With the aids it is drawn all the same.
        for peaking in [false, true] {
            router.setPreview(setup { ($0.split, $0.peaking) = (.before, peaking) })
            let made = try bytes(of: await picture(router, source, light: LightChange(times: .one)))
            let wanted = try bytes(of: router.lut.render(source))
            for start in stride(from: 0, to: made[0].count, by: 640) {
                #expect(made[0][start..<start + 320] == wanted[0][start..<start + 320])
            }
            #expect((made == wanted) == !peaking)
        }
    }

    /// First the light, then the LUT, as on the right: with a negative the two
    /// orders are far apart.
    @Test(arguments: [1, 0.6] as [Float]) func theLightComesBeforeTheLUT(intensity: Float) async throws {
        let router = try FrameRouter()
        let negative = CubeLUT { 1 - $0 }
        try router.lut.setLUT(negative, intensity: intensity)
        router.setPreview(setup { $0.split = .before })
        let source = try frame([0.5, 0.45, 0.4])
        let seen = try color(of: source, x: 10, y: 100)
        func graded(_ rgb: SIMD3<Float>) -> SIMD3<Float> { rgb + (negative.color(for: rgb) - rgb) * intensity }
        let made = try halves(await picture(router, source, light: LightChange(times: [2, 2, 2])))
        #expect(abs(made.left - graded(relit(seen, [2, 2, 2]))).max() < 4.0 / 255, "\(made.left)")
        #expect(abs(made.left - relit(graded(seen), [2, 2, 2])).max() > 20.0 / 255)
        #expect(abs(made.right - graded(seen)).max() < 4.0 / 255)
    }

    /// From the frame of the sensor: the conversion bends what is over white.
    @Test(
        arguments: [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange],
        [LogCase(gain: [0.25, 0.3, 0.2]), LogCase(gain: [0.25, 0.3, 0.2], isNegative: true), LogCase(gain: [12, 12, 12])])
    func theLightOfALog(format: OSType, now: LogCase) async throws {
        // The last one is over white: only the Log still knows how much.
        try await compare([0.488, 0.488, 0.488], format, now)
        try await compare([0.55, 0.5, 0.47], format, now)
        try await compare([0.8, 0.8, 0.8], format, now)
    }

    struct LogCase: Sendable {
        var gain: SIMD3<Float>
        var isNegative = false

        /// The Rec.709 of a colour in that light, worked out here.
        func wanted(_ log: SIMD3<Float>) -> SIMD3<Float> {
            let codes = LogPathTests.inCodes(log)
            func dimmed(_ value: Float, _ gain: Float) -> Float {
                Float(AppleLog.value(AppleLog.light(Double(value)) * Double(gain)))
            }
            let plain = AppleLog.rec709([dimmed(codes.x, gain.x), dimmed(codes.y, gain.y), dimmed(codes.z, gain.z)])
            return isNegative ? 1 - plain : plain
        }
    }

    /// The same of an HDR frame. What is burnt comes down with the rest, and
    /// without the colour of the gains.
    @Test(arguments: [kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange, kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange])
    func theLightOfAnHDR(format: OSType) async throws {
        for gain in [SIMD3(0.5, 0.5, 0.5), SIMD3(0.25, 0.3, 0.2), SIMD3(2, 2, 2), SIMD3(12, 12, 12)] as [SIMD3<Float>] {
            try await compareHDR([0.38, 0.38, 0.38], format, gain)
            try await compareHDR([0.5, 0.45, 0.42], format, gain)
            try await compareHDR([0.75, 0.75, 0.75], format, gain)
        }
        let router = try FrameRouter()
        router.setPreview(setup { $0.split = .before })
        let burnt = try await halves(
            picture(router, try hlgFrame([1, 1, 1], format: format), light: LightChange(times: [0.25, 0.4, 0.15])))
        #expect(burnt.left.max() - burnt.left.min() < 3.0 / 255, "a lamp does not take a colour: \(burnt.left)")
        #expect(burnt.left.min() > 0.85, "nor turns grey: \(burnt.left)")
    }

    private func compareHDR(_ colour: SIMD3<Float>, _ format: OSType, _ gain: SIMD3<Float>) async throws {
        /// The curve of ITU-R BT.2100, from light to signal.
        func signal(_ light: Double) -> Float {
            let scene = light * 0.264965
            return Float(scene <= 1.0 / 12 ? (3 * scene).squareRoot() : 0.17883277 * log(12 * scene - 0.28466892) + 0.55991073)
        }
        func dimmed(_ code: Float, _ gain: Float) -> Float { signal(min(3.774, HLG.light(Double(code)) * Double(gain))) }
        let router = try FrameRouter()
        router.setPreview(setup { $0.split = .before })
        let codes = LogPathTests.inCodes(colour)
        let wanted = HLG.rec709([dimmed(codes.x, gain.x), dimmed(codes.y, gain.y), dimmed(codes.z, gain.z)])
        let made = try halves(await picture(router, try hlgFrame(colour, format: format), light: LightChange(times: gain)))
        #expect(abs(made.left - wanted).max() < 5.0 / 255, "\(gain) \(colour): \(made.left), not \(wanted)")
    }

    private func compare(_ log: SIMD3<Float>, _ format: OSType, _ now: LogCase) async throws {
        let router = try FrameRouter()
        try router.lut.setLUT(now.isNegative ? CubeLUT { 1 - $0 } : nil)
        router.setPreview(setup { $0.split = .before })
        let made = try halves(await picture(router, try logFrame(log, format: format), light: LightChange(times: now.gain)))
        let wanted = now.wanted(log)
        #expect(abs(made.left - wanted).max() < 5.0 / 255, "\(log): \(made.left), not \(wanted)")
    }

    /// How much light a burnt lamp had is not known: not grey, white. After
    /// more than two stops most of what is burnt is no lamp: it comes down.
    @Test func whatIsBurntStaysWhite() async throws {
        let router = try FrameRouter()
        router.setPreview(setup { $0.split = .before })
        for (times, light) in [(0.3, 1), (0.25, 1), (0.125, 0.5), (0.03, 0.12)] as [(Float, Float)] {
            let change = LightChange(times: SIMD3(repeating: times))
            let made = try halves(await picture(router, frame(.one), light: change))
            #expect(abs(made.left - relit(.one, SIMD3(repeating: light))).max() < 2.0 / 255, "\(times): \(made.left)")
        }
    }

    /// A red glove, or skin in the light, has its red at the top long before
    /// it is white: it goes back dark with the rest of the picture.
    @Test(arguments: [SIMD3<Float>(1, 0.15, 0.12), SIMD3(1, 0.78, 0.6), SIMD3(0.98, 0.95, 0.88)])
    func aStrongColourIsNotBurnt(rgb: SIMD3<Float>) async throws {
        let router = try FrameRouter()
        router.setPreview(setup { $0.split = .before })
        let made = try halves(await picture(router, frame(rgb), light: LightChange(times: [0.4, 0.4, 0.4])))
        func dimmed(_ v: Float) -> Float {
            let light = 0.4 * (v < 0.081 ? v / 4.5 : pow((v + 0.099) / 1.099, 1 / 0.45))
            return light < 0.018 ? 4.5 * light : 1.099 * pow(light, 0.45) - 0.099
        }
        let wanted = SIMD3(dimmed(rgb.x), dimmed(rgb.y), dimmed(rgb.z))
        #expect(abs(made.left - wanted).max() < 4.0 / 255, "\(made.left), not \(wanted)")
    }

    /// The diary says how still the left is, on a real phone too.
    @Test func howStillTheLeftIs() async throws {
        let router = try FrameRouter()
        router.setPreview(setup { $0.split = .before })
        let composer = try #require(router.composer)
        let grey = relit(SIMD3(repeating: 0.4), .one)
        _ = try await picture(router, frame(grey), light: LightChange(times: .one))
        for times in [0.5, 0.25, 2] as [Float] {
            let now = relit(grey, SIMD3(repeating: 1 / times))
            _ = try await picture(router, frame(now), light: LightChange(times: SIMD3(repeating: times)))
        }
        let seen = composer.measured
        #expect(seen.keys.sorted() == [-2, -1, 0, 1])
        #expect(seen.values.allSatisfy { Swift.abs($0.x - 0.4) < 0.02 }, "\(seen)")
        let (brighter, darker) = (try #require(seen[-1]), try #require(seen[1]))
        #expect(brighter.y > 0.5 && darker.y < 0.32)
        // Another finger starts again.
        router.setPreview(setup { _ in })
        #expect(composer.measured.count == 4, "still there for the diary")
        router.setPreview(setup { $0.split = .before })
        #expect(composer.measured.isEmpty)
    }

    /// Not known yet: nothing has changed. A value that cannot be read: the
    /// last one that could. Another finger starts again.
    @Test func whatTheCameraDoesNotTell() async throws {
        let router = try FrameRouter()
        router.setPreview(setup { $0.split = .before })
        let grey = try frame(SIMD3(repeating: 0.6))
        let dimmed = relit(SIMD3(repeating: 0.6), [0.5, 0.5, 0.5]).y
        func left(_ light: LightChange?) async throws -> Float { try halves(await picture(router, grey, light: light)).left.y }
        let unreadable = LightChange(times: [.nan, 1, 1])
        #expect(try await Swift.abs(left(nil) - 0.6) < 0.01)
        #expect(try await Swift.abs(left(unreadable) - 0.6) < 0.01)
        #expect(try await Swift.abs(left(Self.dimmer) - dimmed) < 0.01)
        #expect(try await Swift.abs(left(unreadable) - dimmed) < 0.01)
        router.setPreview(setup { _ in })
        router.setPreview(setup { $0.split = .before })
        #expect(try await Swift.abs(left(unreadable) - 0.6) < 0.01, "another finger")
    }

    /// Only the PRO comparison knows of the light.
    @Test func theOtherComparisonsDoNotChange() async throws {
        let source = try chart()
        for split in [PreviewSetup.Split.off, .lut, .candidate(BuiltInLUT.warm.table, intensity: 0.8)] {
            let router = try FrameRouter()
            try router.lut.setLUT(table)
            router.setPreview(setup { ($0.split, $0.zebra) = (split, true) })
            let without = try bytes(of: await picture(router, source))
            #expect(try bytes(of: await picture(router, source, light: Self.dimmer)) == without)
        }
    }

    /// Left on the screen, whichever way the phone is held.
    @Test func itTurnsWithThePhone() async throws {
        let router = try FrameRouter()
        let source = try frame(SIMD3(repeating: 0.6))
        for rotation in [0, 180] {
            router.setPreview(setup { ($0.split, $0.rotation) = (.before, rotation) })
            let made = try halves(await picture(router, source, light: Self.dimmer))
            #expect((made.left.y < made.right.y) == (rotation == 0))
        }
    }

    @Test func aRecordingShowsWhatItRecords() async throws {
        let router = try FrameRouter()
        router.setPreview(setup { $0.split = .before })
        let source = try frame(SIMD3(repeating: 0.8))
        #expect(try await picture(router, source, light: Self.dimmer) !== source)
        #expect(try await picture(router, source, recording: true, light: Self.dimmer) === source)
        #expect(try await picture(router, source, light: Self.dimmer) === source, "nor after it")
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

extension LightChange {
    /// Before there was so many times the light of now.
    init(times gain: SIMD3<Float>) {
        self.init(start: SensorLight(exposure: 8, white: gain), now: SensorLight(exposure: 8, white: .one))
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
        #expect(driver.previews.count == calls, "one light of before, not one per step")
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

    @Test("a camera that starts again has no light of before")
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
