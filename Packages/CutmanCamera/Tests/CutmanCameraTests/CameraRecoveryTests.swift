import Foundation
import Testing

@testable import CutmanCamera

/// A camera that does not start, or dies: tried again by itself, three times,
/// only while it is this screen's; then the page with «Riprova».
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CameraRecoveryTests {
    enum Way: CaseIterable { case configure, start }

    /// Set from a test, read by the camera.
    @MainActor final class Front {
        var isInFront = true
        var ahead = 0.0
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("again-\(UUID().uuidString)")
    private let driver = FakeDriver(.twoLenses)
    private let outside = Outside()
    private let front = Front()

    private func made(pause: Int = 10) throws -> CameraController {
        var environment = outside.environment
        environment.isInFront = { [front] in front.isInFront }
        let camera = CameraController(driver: driver, store: try RecordingStore(root: root), environment: environment)
        camera.retry.pauses = [1, 2, 3].map { .milliseconds($0 * pause) }
        return camera
    }

    private func open(_ camera: CameraController) async { await camera.open(camera: true, microphone: true) }

    private func fail(_ times: Int, _ way: Way) {
        driver.failing = way == .configure ? (times, 0) : (0, times)
    }

    private func count(_ call: String) -> Int { driver.calls.count { $0 == call } }

    private func written(_ camera: CameraController) async -> [CameraFailure] {
        await camera.noting?.value
        return CameraFailureLog(folder: root).all
    }

    // MARK: - Opening

    @Test(arguments: [1, 2, 3], Way.allCases) func itComesBackByItself(_ times: Int, _ way: Way) async throws {
        let camera = try made()
        fail(times, way)
        await open(camera)
        #expect(camera.state == .off, "the usual opening screen")
        try await until { camera.state == .ready }
        #expect(count("reset") == times && count("wide 30") == times + 1, "\(driver.calls)")
        #expect(driver.calls.suffix(3) == ["reset", "wide 30", "start"])
        #expect(camera.failure == nil)
        let failures = await written(camera)
        #expect(failures.map(\.stage) == Array(repeating: way == .configure ? .configure : .notRunning, count: times))
        await camera.record(rotation: 90)
        #expect(camera.state == .recording)
    }

    @Test(arguments: Way.allCases) func thenThePage(_ way: Way) async throws {
        let camera = try made()
        fail(.max, way)
        await open(camera)
        try await until { camera.state == .unavailable(.cameraFailed) }
        #expect(count("wide 30") == 4, "the opening and three more")
        #expect(camera.failure?.code == (way == .configure ? "AVFoundation -11819" : "CutmanCamera.CaptureError 5"))
        let calls = driver.calls
        try await Task.sleep(for: .milliseconds(80))
        #expect(driver.calls == calls, "no more by itself")
        // «Riprova».
        fail(0, way)
        await camera.close()
        await open(camera)
        #expect(camera.state == .ready && camera.failure == nil)
    }

    @Test func backInFrontOnThePage() async throws {
        let camera = try made()
        fail(4, .configure)
        await open(camera)
        try await until { camera.state.isUnavailable }
        await camera.cameToFront()
        #expect(camera.state == .ready)
        let calls = driver.calls
        await camera.cameToFront()
        #expect(driver.calls == calls, "nothing to do for one that works")
    }

    /// iOS says it while `start` is going on, and `start` ends well.
    @Test func anErrorBeforeItIsReady() async throws {
        let camera = try made()
        driver.saysOnStart = .sessionFailed(ErrorCause.chain(FakeDriver.error))
        await open(camera)
        #expect(camera.state == .off)
        #expect(camera.failure?.stage == .start && camera.failure?.code == "AVFoundation -11819")
        try await until { camera.state == .ready }
    }

    @Test func theErrorOfIOSIsTheOneShown() async throws {
        let camera = try made()
        driver.saysOnStart = .sessionFailed(ErrorCause.chain(FakeDriver.error))
        driver.failing = (0, 1)
        await open(camera)
        #expect(camera.failure?.code == "AVFoundation -11819", "not «it does not run»")
        #expect(await written(camera).map(\.stage) == [.start, .notRunning])
    }

    @Test func aLensWithoutARateIsNotTriedAgain() async throws {
        let camera = try made()
        await camera.change { $0.resolution = .hd1080 }
        await open(camera)
        #expect(camera.state == .unavailable(.cameraFailed))
        #expect(driver.calls.isEmpty)
        #expect(await written(camera).map(\.causes.first?.text) == ["noFrameRate"])
    }

    // MARK: - Dying

    @Test func deadWhenReady() async throws {
        let camera = try made()
        await open(camera)
        await camera.handle(.sessionFailed(ErrorCause.chain(FakeDriver.error)))
        #expect(camera.state == .off)
        try await until { camera.state == .ready }
        #expect(driver.calls.suffix(3) == ["reset", "wide 30", "start"])
        #expect(await written(camera).map(\.stage) == [.runtime])
    }

    /// Today's rule: the file is closed, and what comes next is the operator's.
    @Test(arguments: [true, false]) func deadWhileRecording(resumes: Bool) async throws {
        let camera = try made()
        await open(camera)
        await camera.record(rotation: 90)
        await camera.handle(.sessionFailed([]))
        #expect(camera.state == .interrupted(.failure) && outside.recorded.count == 1)
        try await Task.sleep(for: .milliseconds(80))
        #expect(count("reset") == 0 && camera.state == .interrupted(.failure))
        if resumes {
            await camera.record(rotation: 90)
            #expect(camera.state == .recording)
            #expect(driver.calls.suffix(5) == ["reset", "wide 30", "start", "opening", "record 90"])
        } else {
            camera.dismissInterruption()
            try await until { camera.state == .ready }
            #expect(driver.calls.suffix(3) == ["reset", "wide 30", "start"])
        }
    }

    /// «Riprendi» on a camera that still does not start: said, and then tried
    /// again by itself. Never a file without frames.
    @Test func resumedTooSoon() async throws {
        let camera = try made()
        await open(camera)
        await camera.record(rotation: 90)
        await camera.handle(.sessionFailed([]))
        fail(1, .start)
        await camera.record(rotation: 90)
        #expect(camera.startFailed && camera.state == .off && count("opening") == 1)
        try await until { camera.state == .ready }
        #expect(outside.recorded.count == 1)
    }

    @Test func deadAgainAndAgain() async throws {
        let camera = try made()
        await open(camera)
        for _ in 1...3 {
            await camera.handle(.sessionFailed([]))
            try await until { camera.state == .ready }
        }
        await camera.handle(.sessionFailed([]))
        #expect(camera.state == .unavailable(.cameraFailed), "not for ever")
    }

    @Test func allTheTriesAfterItHasWorked() {
        let retry = CameraRetry()
        let start = Date()
        for _ in 1...3 { #expect(retry.next(at: start) {}) }
        retry.works(since: start)
        #expect(!retry.next(at: start.addingTimeInterval(9)) {})
        retry.works(since: start)
        #expect(retry.next(at: start.addingTimeInterval(10)) {})
        retry.cancel()
    }

    @Test func aChangeThatBreaksTheCamera() async throws {
        let camera = try made()
        await open(camera)
        fail(2, .configure)
        #expect(await !camera.change { $0.wantedFPS = 60 })
        #expect(camera.refusal == .cameraFailed && camera.book.current.wantedFPS == 30)
        #expect(camera.state == .off)
        try await until { camera.state == .ready }
    }

    // MARK: - Only while the camera is this screen's

    @Test(arguments: [true, false]) func leavingBetweenTwoTries(toTheScanner: Bool) async throws {
        let camera = try made(pause: 40)
        fail(.max, .configure)
        await open(camera)
        await camera.close()
        if toTheScanner { await camera.lend() }
        let calls = driver.calls
        try await Task.sleep(for: .milliseconds(200))
        #expect(driver.calls == calls && calls.last == "stop")
        #expect(camera.state == .off)
        await camera.cameToFront()
        #expect(driver.calls == calls)
        fail(0, .configure)
        camera.takeBack()
        await open(camera)
        #expect(camera.state == .ready)
    }

    /// Asked while the try is on its way to the camera: it is never started.
    @Test func leavingDuringATry() async throws {
        let camera = try made()
        fail(1, .configure)
        await open(camera)
        let latch = Latch()
        driver.configuring = latch
        try await until { count("reset") == 1 }
        let leaving = Task { await camera.close() }
        try await Task.sleep(for: .milliseconds(20))
        latch.open()
        await leaving.value
        #expect(count("start") == 0 && driver.calls.last == "stop" && camera.state == .off)
    }

    @Test func notBehindAnotherApp() async throws {
        let camera = try made()
        fail(1, .configure)
        front.isInFront = false
        await open(camera)
        let calls = driver.calls
        try await Task.sleep(for: .milliseconds(80))
        #expect(driver.calls == calls && camera.state == .off)
        front.isInFront = true
        await camera.cameToFront()
        #expect(camera.state == .ready)
        #expect(await written(camera).map(\.isInFront) == [false])
    }

    // MARK: - The microphone

    @Test func onlyTheMicrophone() async throws {
        let camera = try made()
        driver.saysOnStart = .sessionFailed([], isMicrophone: true)
        await open(camera)
        try await until { camera.state == .ready }
        #expect(driver.microphones == [true, false] && camera.active?.hasAudio == false)
        await camera.close()
        await open(camera)
        #expect(driver.microphones.last == true && camera.active?.hasAudio == true)
        #expect(await written(camera).map(\.wantsMicrophone) == [true])
    }

    /// The picture never stopped: written down once, not at every change.
    @Test func noInputForTheMicrophone() async throws {
        let camera = try made()
        driver.isDeaf = true
        await open(camera)
        #expect(camera.state == .ready && camera.active?.hasAudio == false && count("reset") == 0)
        let calls = driver.calls.count
        await camera.change { $0.iso = .fixed(800) }
        #expect(Array(driver.calls.dropFirst(calls)) == ["apply"])
        await camera.change { $0.wantedFPS = 60 }
        #expect(await written(camera).map(\.stage) == [.microphone])
        driver.isDeaf = false
        await camera.close()
        await open(camera)
        #expect(camera.active?.hasAudio == true)
    }

    // MARK: - What is written

    @Test func theReason() async throws {
        let camera = try made()
        await camera.change { $0.wantedFPS = 60 }
        let under = NSError(domain: NSOSStatusErrorDomain, code: -12782)
        await open(camera)
        await camera.handle(
            .sessionFailed(
                ErrorCause.chain(
                    NSError(
                        domain: "AVFoundationErrorDomain", code: -11800,
                        userInfo: [NSLocalizedDescriptionKey: "AirPods di Mario", NSUnderlyingErrorKey: under]))))
        let failure = try #require(await written(camera).first)
        #expect(failure.causes.map(\.code) == [-11800, -12782] && failure.causes.allSatisfy { $0.text.isEmpty })
        #expect(failure.code == "AVFoundation -11800 · NSOSStatus -12782")
        #expect(failure.lens == "wide" && failure.fps == 60 && failure.size == "3840x2160")
        #expect(failure.format == .standard && failure.wantsMicrophone == true && failure.isInFront)
        #expect(failure.audioRoute == ["in MicrophoneBuiltIn"])
    }

    @Test func anotherAppOnlyWhenIOSSaysSo() {
        func failure(_ code: Int) -> CameraFailure {
            CameraFailure(
                stage: .runtime, causes: [ErrorCause(domain: "AVFoundationErrorDomain", code: code, text: "")],
                isInFront: true)
        }
        #expect(failure(-11815).isInUseElsewhere)
        #expect(!failure(-11819).isInUseElsewhere && !failure(-11804).isInUseElsewhere)
    }
}
