import Foundation
import Testing

@testable import CutmanCamera

/// «Formato» through the camera: what it is set to, what is recorded, how much
/// fits.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct FormatControllerTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("format-\(UUID().uuidString)")
    private let outside = Outside()

    /// Only the 1x has the 10 bit colours.
    private let driver = FakeDriver(
        CameraCapabilities(
            lenses: CameraCapabilities.twoLenses.lenses.map {
                let both = $0.formats.flatMap { format in
                    VideoResolution.allCases.map { size in
                        var format = format
                        format.resolution = size
                        return format
                    }
                }
                let deep = $0.id == "wide" ? both : []
                return LensCapability(id: $0.id, zoom: $0.zoom, formats: both, logFormats: deep, hdrFormats: deep)
            }))

    private func opened(regia: RegiaUse = .byItself) async throws -> CameraController {
        outside.totalBytes = 255_800_000_000
        outside.freeBytes = 100_000_000_000
        var environment = outside.environment
        environment.regia = { regia }
        let camera = CameraController(driver: driver, store: try RecordingStore(root: root), environment: environment)
        await camera.open(camera: true, microphone: true)
        return camera
    }

    private func choose(
        _ camera: CameraController, _ codec: CodecFamily, _ colour: VideoColour, megabits: Int = 60
    ) async -> Bool {
        await camera.change {
            $0.saveFormat = .custom
            ($0.custom.codec, $0.custom.colour, $0.custom.megabits) = (codec, colour, megabits)
        }
    }

    @Test func onlyTheColoursRestartTheCamera() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = try await opened()
        func configures() -> Int { driver.calls.filter { $0 == "wide 30" }.count }
        let before = configures()
        #expect(await choose(camera, .hevc, .rec709) && configures() == before, "the same frames as the Standard")
        #expect(await choose(camera, .proRes, .rec709) && configures() == before)
        #expect(await choose(camera, .h264, .rec709, megabits: 15) && configures() == before)
        #expect(await choose(camera, .hevc, .hdr) && configures() == before + 1)
        #expect(driver.configured?.fileFormat.colour == .hdr)
        #expect(await choose(camera, .hevc, .hdr, megabits: 120) && configures() == before + 1)
        #expect(await choose(camera, .proRes, .hdr) && configures() == before + 2, "4:2:2")
        #expect(await camera.change { $0.saveFormat = .standard } && configures() == before + 3)
        #expect(camera.conditions.colours == Set(VideoColour.allCases))
    }

    @Test func aLensWithoutHDR() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = try await opened()
        driver.framesToFilm = 10
        #expect(await choose(camera, .hevc, .hdr))
        await camera.record(rotation: 0)
        #expect(await camera.select(lens: "tele") == false && camera.refusal == .lensWithout(.hdr, fps: 30))
        #expect(camera.refusal?.text.contains("non ha l'HDR a 30 fps") == true)
        #expect(await camera.change { $0.custom.megabits = 30 } == false, "it is the file being written")
        #expect(camera.refusal == .whileRecording([.custom]))
        #expect(camera.refusal?.text.contains("non si cambiano formato e stabilizzazione") == true)
        await camera.stop()
        #expect(await camera.select(lens: "tele"))
        #expect(driver.configured?.fileFormat == .standard && camera.book.current.saveFormat == .custom)
        #expect(camera.nextPlan.second == nil && camera.nextPlan.notice?.title == "HEVC HDR non disponibile")
        #expect(await camera.select(lens: "wide"))
        #expect(camera.nextPlan.second?.format.colour == .hdr && camera.nextPlan.notice == nil, "it comes back")
    }

    /// The file does not change: a preset is not refused for «Personalizzato»
    /// when nobody uses it, and its values come with it.
    @Test func aPresetWithACustomFormatNotInUse() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = try await opened()
        #expect(try await camera.use { _ = try $0.create(named: "Ring") })
        let ring = try #require(camera.book.activeID)
        #expect(await camera.change { $0.custom.megabits = 120 })
        #expect(!camera.book.isModified)
        await camera.record(rotation: 0)
        let done = try await camera.selectPreset(ring)
        #expect(done.isApplied && camera.refusal == nil && camera.book.current.custom == CustomFormat())
        let undo = try #require(done.undo)
        #expect(await camera.undoPreset(undo) && camera.book.current.custom.megabits == 120)
        #expect(try await camera.restore(.app).isApplied && camera.book.current == CameraSettings())
        #expect(await choose(camera, .hevc, .hdr) == false)
        #expect(camera.refusal == .whileRecording([.saveFormat, .custom]))
        await camera.stop()
    }

    @Test func h264WhereItCannotBe() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        driver.lacksH264 = true
        let camera = try await opened()
        #expect(await choose(camera, .h264, .rec709))
        #expect(camera.conditions.codecs == [.hevc, .proRes])
        #expect(camera.nextPlan.second == nil && camera.nextPlan.main != nil && camera.nextPlan.notice != nil)
    }

    /// Both files, the real ones; one in the queue, both for the gallery.
    @Test(arguments: [RegiaUse.byItself, .notInUse]) func everyFormatIsRecorded(regia: RegiaUse) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = try await opened(regia: regia)
        driver.framesToFilm = 20
        for (codec, colour) in [
            (CodecFamily.h264, VideoColour.rec709), (.hevc, .hdr), (.hevc, .rec709), (.proRes, .hdr), (.proRes, .rec709),
        ] {
            let before = outside.recorded.count
            #expect(await choose(camera, codec, colour))
            let wanted = camera.book.current.fileFormat
            await camera.record(rotation: 0)
            #expect(camera.state == .recording && camera.storage.takePlan?.second?.format == wanted)
            await camera.stop()
            try await until { outside.recorded.count == before + (regia == .notInUse ? 1 : 2) }
            let made = outside.recorded[before...]
            #expect(Set(made.map(\.kind.format)) == (regia == .notInUse ? [wanted] : [.standard, wanted]))
            #expect(made.allSatisfy { $0.kind.isForRegia == ($0.kind.format == .standard) && $0.state == .finished })
            #expect(made.first { $0.kind.format == wanted }?.gallery == .wanted)
            #expect(camera.lastClosed?.files == 1 && camera.lastClosed?.problem == nil)
        }
    }

    @Test func proResOnThePhone() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = try await opened()
        let light = try #require(camera.minutesLeft)
        #expect(await camera.change { $0.saveFormat = .logProRes })
        #expect(camera.nextPlan.hasProResOnPhone && camera.nextPlan.notice == nil)
        // 99 GB: 6.63 written and 6.63 to copy, 0.2 and 0.2 for the regia.
        #expect(camera.minutesLeft == 7 && light > 100)
        #expect(camera.space == .warning(minutes: 7))
        // Less than a tenth free: known at the next second, and said.
        outside.freeBytes = 25_000_000_000
        await camera.tick()
        #expect(camera.nextPlan.second?.format == .log && camera.nextPlan.notice != nil)
        outside.freeBytes = 100_000_000_000
        #expect(await camera.change { $0.wantedFPS = 60 })
        #expect(camera.nextPlan.second?.format == .log, "4K 60 only on a drive")
        #expect(await camera.change { $0.resolution = .hd1080 })
        await camera.tick()
        #expect(camera.nextPlan.second?.format == .logProRes)
    }

    /// The minutes count with the choice, and a measure is only of its format.
    @Test func theMinutesFollowTheBitrate() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let camera = try await opened()
        var last = Int.max
        for megabits in [15, 30, 60, 120] {
            #expect(await choose(camera, .hevc, .rec709, megabits: megabits))
            let now = try #require(camera.minutesLeft)
            #expect(now < last)
            last = now
        }
        // The fake writes 300 MB in a minute, for the Standard.
        #expect(await camera.change { $0.saveFormat = .standard })
        await camera.record(rotation: 0)
        await camera.stop()
        #expect(camera.rates[.standard] == 300_000_000 && camera.rates[.log] == 400_000_000)
        let saved = try #require(outside.saved)
        let memory = try #require(CameraMemory.read(saved).memory)
        #expect(memory.measured == ["uhd4K-30": 300_000_000])
    }

    /// What earlier versions measured is still of its format.
    @Test func theRatesWrittenBefore() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        var memory = CameraMemory()
        memory.measured = [
            "uhd4K-30": 190_000_000, "uhd4K-30-log": 380_000_000, "uhd4K-30-logProRes": 6_000_000_000,
            "uhd4K-30-hevc-hdr": 390_000_000, "uhd4K-30-later": 1, "uhd4K-60": 5,
        ]
        outside.saved = try JSONEncoder().encode(memory)
        let camera = try await opened()
        #expect(camera.rates[.standard] == 190_000_000 && camera.rates[.log] == 380_000_000)
        #expect(camera.rates[.logProRes] == 6_000_000_000 && camera.rates[.hdr] == 390_000_000)
    }
}
