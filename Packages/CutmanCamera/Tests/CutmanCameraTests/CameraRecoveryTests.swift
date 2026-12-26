import Foundation
import Testing

@testable import CutmanCamera

/// A camera that does not start, or dies: tried again by itself, only while it
/// is this screen's; after three quick tries there is the page with «Riprova»,
/// and the others go on behind it.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CameraRecoveryTests {
    enum Way: CaseIterable { case configure, start }

    /// Set from a test, read by the camera.
    @MainActor final class Front {
        var isInFront = true
    }

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("again-\(UUID().uuidString)")
    private let driver = FakeDriver(.twoLenses)
    private let outside = Outside()
    private let front = Front()

    /// - Parameter slow: between two tries behind the page; hours, unless a
    ///   test is about them.
    private func made(pause: Int = 10, slow: Int = 3_600_000) throws -> CameraController {
        var environment = outside.environment
        environment.journal = CameraJournal(folder: root)
        environment.isInFront = { [front] in front.isInFront }
        let camera = CameraController(driver: driver, store: try RecordingStore(root: root), environment: environment)
        camera.retry.pauses = [1, 2, 3].map { .milliseconds($0 * pause) }
        camera.retry.slowPause = .milliseconds(slow)
        camera.frameSeconds = 0.1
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
        #expect(await written(camera).map(\.stage) == [way == .configure ? .configure : .notRunning], "the same: once")
        await camera.record(rotation: 90)
        #expect(camera.state == .recording)
    }

    @Test(arguments: Way.allCases) func thenThePage(_ way: Way) async throws {
        let camera = try made()
        fail(.max, way)
        await open(camera)
        try await until { camera.state == .unavailable(.cameraFailed) }
        #expect(count("wide 30") == 4, "the opening and three more")
        #expect(camera.failure?.code == (way == .configure ? "AVFoundation -11819" : "notRunning"))
        let calls = driver.calls
        try await Task.sleep(for: .milliseconds(80))
        #expect(driver.calls == calls, "no more by itself")
        // «Riprova», twice.
        await camera.close()
        await open(camera)
        #expect(camera.state == .off, "with the quick tries again")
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
        // Once more, with its card on the screen.
        await camera.handle(.sessionFailed([]))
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

    @Test func thePauses() {
        let retry = CameraRetry()
        let start = Date()
        let all = (1...5).map { _ in retry.next(at: start) {} }
        #expect(all == [.milliseconds(500), .seconds(1), .seconds(2), .seconds(5), .seconds(5)])
        retry.works(since: start)
        #expect(retry.next(at: start.addingTimeInterval(9)) {} == .seconds(5), "it has not really worked")
        retry.works(since: start)
        #expect(retry.next(at: start.addingTimeInterval(10)) {} == .milliseconds(500) && !retry.isSlow)
        retry.cancel()
    }

    // MARK: - Behind the page

    @Test func itHealsLater() async throws {
        let camera = try made(pause: 1, slow: 20)
        fail(12, .configure)
        await open(camera)
        try await until { camera.state.isUnavailable }
        var others: [RecordingState] = []
        try await until {
            if !camera.state.isUnavailable { others.append(camera.state) }
            return camera.state == .ready
        }
        #expect(others.allSatisfy { $0 == .ready }, "the page stays until the camera is there")
        #expect(count("wide 30") == 13 && count("opening") == 0)
        #expect(await written(camera).count == 1)
        let lines = try #require(await camera.environment.journal?.text()).split(separator: "\n")
        #expect(lines.count < 20 && lines.last?.contains("the camera is on") == true, "\(lines)")
        #expect(lines.contains { $0.contains("left out") })
    }

    @Test func aFormatTheLensHas() async throws {
        let camera = try made(pause: 1, slow: 20)
        await camera.change { $0.resolution = .hd1080 }
        await open(camera)
        #expect(camera.state.isUnavailable)
        await camera.change { $0.resolution = .uhd4K }
        try await until { camera.state == .ready }
    }

    /// `CameraHost.reopen`: at once, and one try at a time.
    @Test(arguments: [1, .max]) func tappedDuringAPause(fails: Int) async throws {
        let camera = try made(pause: 40, slow: 60)
        fail(fails, .configure)
        await open(camera)
        if fails > 1 { try await until { camera.state.isUnavailable } }
        fail(0, .configure)
        let before = count("wide 30")
        await camera.close()
        await open(camera)
        #expect(camera.state == .ready && count("wide 30") == before + 1)
        try await Task.sleep(for: .milliseconds(200))
        #expect(count("wide 30") == before + 1, "the one that waited is forgotten")
    }

    @Test func leavingThePage() async throws {
        let camera = try made(pause: 1, slow: 40)
        fail(.max, .configure)
        await open(camera)
        try await until { camera.state.isUnavailable }
        await camera.close()
        let calls = driver.calls
        try await Task.sleep(for: .milliseconds(200))
        #expect(driver.calls == calls && camera.state == .off)
    }

    @Test func thePageBehindAnotherApp() async throws {
        let camera = try made(pause: 1, slow: 20)
        fail(.max, .configure)
        await open(camera)
        try await until { camera.state.isUnavailable }
        front.isInFront = false
        try await Task.sleep(for: .milliseconds(60))
        let calls = driver.calls
        try await Task.sleep(for: .milliseconds(100))
        #expect(driver.calls == calls)
        fail(0, .configure)
        front.isInFront = true
        await camera.cameToFront()
        #expect(camera.state == .ready)
    }

    // MARK: - Without frames

    @Test func itRunsAndGivesNothing() async throws {
        let camera = try made()
        driver.isBlind = true
        await open(camera)
        #expect(camera.state == .off && camera.failure?.code == "noFrames")
        driver.isBlind = false
        try await until { camera.state == .ready }
        #expect(count("reset") >= 1)
    }

    /// They come when iOS gives the camera back; if not, the camera is dead.
    @Test(arguments: [true, false]) func heldByIOS(theyCome: Bool) async throws {
        let camera = try made()
        driver.isBlind = true
        driver.saysOnStart = .interrupted(.otherApp)
        await open(camera)
        #expect(camera.state == .ready && camera.isSessionInterrupted && camera.failure == nil)
        try await Task.sleep(for: .milliseconds(150))
        await camera.tick()
        #expect(camera.state == .ready && count("reset") == 0)
        await camera.handle(.interruptionEnded)
        await camera.tick()
        #expect(camera.state == .ready, "a moment to come back")
        driver.isBlind = !theyCome
        try await Task.sleep(for: .milliseconds(150))
        await camera.tick()
        #expect(camera.state == (theyCome ? .ready : .off))
        #expect(await written(camera).map(\.stage) == (theyCome ? [] : [.noFrames]))
    }

    /// «Riprendi» on a session made again: cut, never a take of nothing.
    @Test func aTakeWithoutFrames() async throws {
        let camera = try made()
        await open(camera)
        await camera.record(rotation: 90)
        await camera.handle(.sessionFailed([]))
        driver.isBlind = true
        let latch = Latch()
        driver.opening = latch
        let recording = Task { await camera.record(rotation: 90) }
        try await until { count("opening") == 2 }
        try await Task.sleep(for: .milliseconds(150))
        await camera.tick()
        #expect(camera.state == .opening, "not while a take is being opened")
        latch.open()
        await recording.value
        #expect(camera.state == .recording)
        await camera.tick()
        #expect(camera.state == .interrupted(.failure))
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

    /// «Riprova» while a try waits for its frames: that one ends without being
    /// written down as a failure.
    @Test func tappedDuringATry() async throws {
        let camera = try made()
        camera.frameSeconds = 20
        driver.isBlind = true
        fail(1, .configure)
        await open(camera)
        try await until { count("start") == 1 }
        await camera.close()
        driver.isBlind = false
        await open(camera)
        #expect(camera.state == .ready && camera.failure == nil)
        try await Task.sleep(for: .milliseconds(80))
        #expect(count("wide 30") == 3, "\(driver.calls)")
        #expect(await written(camera).map(\.stage) == [.configure])
    }

    @Test func notBehindAnotherApp() async throws {
        let camera = try made()
        fail(1, .configure)
        front.isInFront = false
        await open(camera)
        let calls = driver.calls
        // The try comes, and is put off: on a busy Mac not within a set time.
        let journal = try #require(camera.environment.journal)
        while await !journal.text().contains("it waits") { try await Task.sleep(for: .milliseconds(5)) }
        #expect(driver.calls == calls && camera.state == .off)
        front.isInFront = true
        await camera.cameToFront()
        // On a slow Mac the try may not have come up yet: then it comes now.
        try await until { camera.state == .ready }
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
