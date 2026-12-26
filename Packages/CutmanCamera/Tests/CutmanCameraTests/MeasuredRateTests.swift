import Foundation
import Testing

@testable import CutmanCamera

/// «Quanto si può ancora registrare»: too many minutes is the dangerous side.
@MainActor
struct MeasuredRateTests {
    private let driver = FakeDriver(.twoLenses)
    private let outside = Outside()

    private func opened() async throws -> CameraController {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rate-\(UUID().uuidString)")
        let camera = CameraController(
            driver: driver, store: try RecordingStore(root: root), environment: outside.environment)
        await camera.open(camera: true, microphone: true)
        await camera.change {
            $0.resolution = .uhd4K
            $0.wantedFPS = 30
        }
        return camera
    }

    /// The minutes shown before and after a take that left this file.
    private func minutes(
        seconds: Double, bytes: Int64, frames: Int, cut: Bool = false
    ) async throws -> (before: Int, after: Int) {
        let camera = try await opened()
        let before = try #require(camera.minutesLeft)
        driver.whole = RecordedFile(
            url: URL(fileURLWithPath: "/"), seconds: seconds, bytes: bytes, frames: frames, dropped: 0)
        await camera.record(rotation: 0)
        if cut { await camera.handle(.recordingFailed("disk")) } else { await camera.stop() }
        await camera.tick()
        return (before, try #require(camera.minutesLeft))
    }

    @Test("an almost empty file of 84 seconds says nothing: «273089 h» was one of these")
    func almostEmpty() async throws {
        let left = try await minutes(seconds: 84, bytes: 30_000, frames: 2)
        #expect(left.before > 0 && left.after == left.before)
    }

    @Test("a covered lens, every frame there: never more than the double")
    func covered() async throws {
        let left = try await minutes(seconds: 84, bytes: 2_000_000, frames: 2520)
        #expect(left.after > left.before && left.after <= left.before * 2 + 1)
    }

    @Test("short, or cut by a failure: not a measure", arguments: [true, false])
    func notAMeasure(cut: Bool) async throws {
        let seconds = cut ? 60.0 : 12
        let left = try await minutes(seconds: seconds, bytes: Int64(seconds * 6_000_000), frames: Int(seconds) * 30, cut: cut)
        #expect(left.after == left.before)
    }

    @Test("an ordinary take is believed")
    func ordinary() async throws {
        // 250 MB a minute instead of 200.
        let left = try await minutes(seconds: 120, bytes: 500_000_000, frames: 3600)
        #expect(abs(Double(left.after) / Double(left.before) - 0.8) < 0.01)
    }

    @Test("what an older version wrote down is bounded too; so are the Log and the drive")
    func bounded() throws {
        #expect(MeasuredRate.bounded(21, nominal: 200) == 100 && MeasuredRate.bounded(nil, nominal: 200) == 200)
        #expect(MeasuredRate.bounded(9_000, nominal: 200) == 800 && MeasuredRate.bounded(210, nominal: 200) == 210)
        let rates = FormatRates(nominal: 200_000_000, measured: [.standard: 3, .log: 3], resolution: .uhd4K, fps: 30)
        #expect(rates[.standard] == 100_000_000 && rates[.log] == 200_000_000 && rates[.logProRes] > 6_000_000_000)
        let drive = ExternalDrive(
            id: "T7", name: "Samsung T7", freeBytes: ExternalDrive.reserve + 2_000_000_000, isRecommended: true)
        let plan = TakePlan(
            format: .log, target: .drive(id: "T7", name: "Samsung T7"),
            now: SaveConditions(regia: .notInUse, hasLog: true, hasDrives: true), drives: [drive])
        #expect(try #require(plan.driveSpace(of: drive, rates: rates)).minutesLeft() == 10)
    }
}
