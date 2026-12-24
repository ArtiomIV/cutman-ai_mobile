import Foundation
import Testing

@testable import CutmanCamera

@MainActor
struct CameraControllerTests {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("ctl-\(UUID().uuidString)")
    private let outside = Outside()
    private let driver: FakeDriver

    init() {
        driver = FakeDriver(.twoLenses)
    }

    private func controller() throws -> CameraController {
        CameraController(driver: driver, store: try RecordingStore(root: root), environment: outside.environment)
    }

    private func opened() async throws -> CameraController {
        let camera = try controller()
        await camera.open(camera: true, microphone: true)
        #expect(camera.state == .ready)
        return camera
    }

    @Test func opensOnThe1x() async throws {
        let camera = try await opened()
        #expect(camera.lensID == "wide")
        #expect(driver.calls == ["wide 30", "start"])
    }

    @Test func deniedSaysSo() async throws {
        let camera = try controller()
        await camera.open(camera: false, microphone: true)
        #expect(camera.state == .unavailable(.cameraDenied))
        #expect(driver.calls.isEmpty)
    }

    @Test func theLensLowersTheRateAndGivesItBack() async throws {
        let camera = try await opened()
        await camera.change { $0.wantedFPS = 120 }
        #expect(camera.active?.fps == 120)
        await camera.select(lens: "tele")
        #expect(camera.active?.fps == 60)
        #expect(camera.frameRateLimit == .lens)
        #expect(camera.book.current.wantedFPS == 120)
        await camera.select(lens: "wide")
        #expect(camera.active?.fps == 120)
        #expect(camera.frameRateLimit == nil)
    }

    @Test func whileRecordingRateAndSizeStay() async throws {
        let camera = try await opened()
        await camera.change { $0.wantedFPS = 120 }
        await camera.record(rotation: 90)
        #expect(camera.state == .recording)
        #expect(!camera.canSelect(lens: "tele"))
        #expect(await camera.select(lens: "tele") == false)
        #expect(await camera.change { $0.wantedFPS = 30 } == false)
        #expect(camera.book.current.wantedFPS == 120)
        #expect(await camera.change { $0.iso = .fixed(400) })
        #expect(camera.active?.fps == 120)
        await camera.stop()
        #expect(camera.state == .ready)
        #expect(camera.canSelect(lens: "tele"))
    }

    @Test func aRecordingIsHandedOver() async throws {
        let camera = try await opened()
        await camera.record(rotation: 0)
        await camera.stop()
        #expect(outside.recorded.count == 1)
        #expect(outside.recorded.first?.state == .finished)
        #expect(outside.recorded.first?.gallery == .wanted)
        #expect(driver.calls.suffix(4) == ["opening", "record 0", "closing", "closed"])
    }

    @Test(arguments: [
        CaptureEvent.interrupted(.phoneCall), .pressure(.shutdown), .recordingFailed("x"), .sessionFailed("x"),
    ])
    func whateverHappensTheFileIsKept(_ event: CaptureEvent) async throws {
        let camera = try await opened()
        await camera.record(rotation: 90)
        await camera.handle(event)
        #expect(outside.recorded.count == 1)
        #expect(camera.state.isInterrupted)
        // After a heat stop the phone must cool first, after a call it must end.
        await camera.handle(.interruptionEnded)
        await camera.handle(.pressure(.normal))
        await camera.record(rotation: 90)
        #expect(camera.state == .recording, "«Riprendi»: a second file")
        await camera.stop()
        #expect(outside.recorded.count == 2)
    }

    @Test func onlyACutRecordingStaysOnTheScreen() async throws {
        let camera = try await opened()
        await camera.handle(.interrupted(.background))
        #expect(camera.state == .interrupted(.background))
        await camera.handle(.interruptionEnded)
        #expect(camera.state == .ready)
        await camera.record(rotation: 90)
        await camera.handle(.interrupted(.phoneCall))
        await camera.handle(.interruptionEnded)
        #expect(camera.state == .interrupted(.phoneCall))
    }

    @Test func leavingTheScreenKeepsTheFile() async throws {
        let camera = try await opened()
        await camera.record(rotation: 90)
        await camera.close()
        #expect(outside.recorded.count == 1)
        #expect(camera.state == .off)
        #expect(driver.calls.last == "stop")
    }

    @Test func anEmptyFileLeavesNoTrace() async throws {
        let camera = try await opened()
        driver.ends = .empty
        await camera.record(rotation: 90)
        await camera.stop()
        #expect(outside.recorded.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func spaceEndsTheRecordingAndForbidsAnother() async throws {
        let camera = try await opened()
        await camera.record(rotation: 90)
        outside.freeBytes = SpaceBudget.reserve
        await camera.tick()
        #expect(camera.state == .interrupted(.noSpace))
        #expect(outside.recorded.count == 1)
        await camera.record(rotation: 90)
        #expect(camera.state == .interrupted(.noSpace))
    }

    @Test func everythingIsRememberedPresetsOnlyWithTheButton() async throws {
        let camera = try await opened()
        try await camera.use { try $0.create(named: "Ring") }
        await camera.change { $0.iso = .fixed(800) }
        await camera.select(lens: "tele")
        camera.setGalleryCopy(false)
        let again = try controller()
        #expect(again.lensID == "tele")
        #expect(!again.galleryCopy)
        #expect(again.book.current.iso == .fixed(800))
        #expect(again.book.isModified)
        #expect(again.book.active?.settings.iso == .auto)
    }

    @Test func at120TheStabilizationGoesOffAndComesBack() async throws {
        let camera = try await opened()
        #expect(camera.active?.stabilization == .standard && !camera.isStabilizationOffForRate)
        await camera.change { $0.wantedFPS = 120 }
        #expect(camera.isStabilizationOffForRate)
        #expect(camera.book.current.stabilization == .standard, "the choice stays")
        await camera.change { $0.wantedFPS = 60 }
        #expect(camera.active?.stabilization == .standard && !camera.isStabilizationOffForRate)
        await camera.change { $0.stabilization = .off; $0.wantedFPS = 120 }
        #expect(!camera.isStabilizationOffForRate, "nothing to say: it was off already")
    }

    @Test(arguments: [(fps: 60, stops: false), (fps: 120, stops: true)])
    func criticalHeatEndsOnlyTheFastRates(fps: Int, stops: Bool) async throws {
        let camera = try await opened()
        await camera.change { $0.wantedFPS = fps }
        await camera.record(rotation: 90)
        await camera.handle(.pressure(.serious))
        #expect(camera.state == .recording)
        await camera.handle(.pressure(.critical))
        #expect(camera.state == (stops ? .interrupted(.heat) : .recording))
        #expect(outside.recorded.count == (stops ? 1 : 0))
        guard stops else { return }
        await camera.record(rotation: 90)
        #expect(camera.state == .interrupted(.heat), "not until it cools")
        await camera.handle(.pressure(.serious))
        await camera.record(rotation: 90)
        #expect(camera.state == .recording)
    }

    @Test func aDeletedLUTIsSaidAndRecordingGoesOn() async throws {
        let camera = try await opened()
        await camera.change { $0.lutID = BuiltInLUT.warm.rawValue }
        #expect(driver.hasLUT && !camera.isLUTMissing)
        await camera.change { $0.lutID = "gone" }
        #expect(!driver.hasLUT && camera.isLUTMissing)
        await camera.record(rotation: 90)
        #expect(camera.state == .recording)
    }

    @Test func theLUTLimitCountsOnlyWithALUT() async throws {
        let camera = try await opened()
        camera.lutFrameRateLimit = 60
        await camera.change { $0.wantedFPS = 120 }
        #expect(camera.active?.fps == 120)
        await camera.change { $0.lutID = BuiltInLUT.warm.rawValue }
        #expect(camera.active?.fps == 60 && camera.frameRateLimit == .lut)
        await camera.change { $0.lutID = nil }
        #expect(camera.active?.fps == 120)
    }
}
