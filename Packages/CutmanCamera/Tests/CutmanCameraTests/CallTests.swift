import Foundation
import Testing

@testable import CutmanCamera

/// A phone call has the sound: the camera films without it, and the sound is
/// back by itself after the call, never in the middle of a take.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CallTests {
    /// Set from a test, read by the camera.
    @MainActor final class Phone {
        var isInCall = false
    }

    /// As the iPhone said it on 27/12/2026: the frames come, then this.
    static let taken = CaptureEvent.sessionFailed(
        ErrorCause.chain(
            NSError(
                domain: "AVFoundationErrorDomain", code: -11800,
                userInfo: [NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: 561_017_449)])))

    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("call-\(UUID().uuidString)")
    private let driver = FakeDriver(.twoLenses)
    private let outside = Outside()
    private let phone = Phone()

    private func made() throws -> CameraController {
        var environment = outside.environment
        environment.isInCall = { [phone] in phone.isInCall }
        let camera = CameraController(driver: driver, store: try RecordingStore(root: root), environment: environment)
        camera.retry.pauses = [.milliseconds(10), .milliseconds(20), .milliseconds(30)]
        camera.soundPauses = [.milliseconds(10), .milliseconds(20), .milliseconds(30)]
        camera.frameSeconds = 0.1
        return camera
    }

    private func open(_ camera: CameraController) async { await camera.open(camera: true, microphone: true) }

    private func call(_ isInCall: Bool, _ camera: CameraController) {
        phone.isInCall = isInCall
        camera.callsChanged()
    }

    /// Open in the middle of a call.
    private func openedInCall() async throws -> CameraController {
        let camera = try made()
        phone.isInCall = true
        driver.saysOnStart = Self.taken
        await open(camera)
        try await until { camera.state == .ready }
        return camera
    }

    private func rest() async { try? await Task.sleep(for: .milliseconds(150)) }

    @Test func openedDuringACall() async throws {
        let camera = try await openedInCall()
        #expect(driver.microphones == [true, false], "one failure, not one every five seconds")
        #expect(camera.isMicrophoneTaken && camera.active?.hasAudio == false && camera.failure == nil)
        await rest()
        #expect(driver.microphones == [true, false], "not asked again during the call")
        await camera.record(rotation: 90)
        #expect(camera.state == .recording)
        await camera.stop()
        #expect(camera.state == .ready && outside.recorded.count == 1)
    }

    @Test func theSoundIsBackAfterTheCall() async throws {
        let camera = try await openedInCall()
        let resets = driver.calls.count { $0 == "reset" }
        call(false, camera)
        try await until { camera.active?.hasAudio == true }
        #expect(!camera.isMicrophoneTaken && camera.state == .ready)
        #expect(driver.calls.count { $0 == "reset" } == resets, "the picture stays")
    }

    @Test func notInTheMiddleOfATake() async throws {
        let camera = try await openedInCall()
        await camera.record(rotation: 90)
        let before = driver.microphones
        call(false, camera)
        await rest()
        #expect(driver.microphones == before && camera.state == .recording && camera.isMicrophoneTaken)
        await camera.stop()
        try await until { camera.active?.hasAudio == true }
        #expect(outside.recorded.count == 1)
    }

    /// iOS stops the whole session: the picture would be still to the end.
    @Test(arguments: [true, false]) func answeredWithTheCameraOpen(callIsKnownFirst: Bool) async throws {
        let camera = try made()
        await open(camera)
        if callIsKnownFirst { call(true, camera) }
        #expect(camera.state == .ready && driver.microphones == [true])
        await camera.handle(.interrupted(.phoneCall))
        if !callIsKnownFirst {
            #expect(camera.isSessionInterrupted, "it only rings: iOS gives the camera back by itself")
            call(true, camera)
        }
        try await until { camera.state == .ready }
        #expect(!camera.isSessionInterrupted && camera.isMicrophoneTaken && driver.microphones == [true, false])
        call(false, camera)
        try await until { camera.active?.hasAudio == true }
    }

    @Test func refusedCall() async throws {
        let camera = try made()
        await open(camera)
        await camera.handle(.interrupted(.phoneCall))
        await camera.handle(.interruptionEnded)
        camera.callsChanged()
        await rest()
        #expect(camera.state == .ready && camera.active?.hasAudio == true && driver.microphones == [true])
    }

    /// The file so far is safe; «Riprendi» works during the call, without the
    /// sound, and after it, with the sound.
    @Test(arguments: [true, false], [true, false]) func answeredInATake(isError: Bool, resumesInCall: Bool) async throws {
        let camera = try made()
        await open(camera)
        await camera.record(rotation: 90)
        phone.isInCall = true
        await camera.handle(isError ? Self.taken : .interrupted(.phoneCall))
        #expect(camera.state == .interrupted(.phoneCall) && camera.lastClosed?.cause == .phoneCall)
        #expect(outside.recorded.count == 1 && !camera.isSessionInterrupted)
        await rest()
        #expect(camera.state == .interrupted(.phoneCall), "its card stays")
        if !resumesInCall {
            call(false, camera)
            try await until { !camera.isMicrophoneTaken }
        }
        await camera.record(rotation: 90)
        #expect(camera.state == .recording && camera.active?.hasAudio == !resumesInCall)
        await camera.stop()
        #expect(outside.recorded.count == 2)
    }

    /// Not a call: a few tries, then the picture is left alone to the next `open`.
    @Test func somebodyElseKeepsTheSound() async throws {
        let camera = try made()
        driver.saysOnStart = Self.taken
        await open(camera)
        for tries in 1...3 {
            try await until { driver.microphones.count { $0 } == tries + 1 && camera.state == .ready }
            await camera.handle(Self.taken)
        }
        try await until { camera.state == .ready }
        await rest()
        #expect(driver.microphones.count { $0 } == 4 && !camera.isMicrophoneTaken)
        #expect(camera.active?.hasAudio == false)
        await camera.close()
        await open(camera)
        #expect(camera.active?.hasAudio == true)
    }

    @Test func closedMeanwhile() async throws {
        let camera = try await openedInCall()
        call(false, camera)
        await camera.close()
        let before = driver.calls
        await rest()
        #expect(camera.state == .off && driver.calls == before)
    }
}
